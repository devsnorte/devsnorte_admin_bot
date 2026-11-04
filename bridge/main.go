// Command wa-bridge is a transport-only WhatsApp <-> Phoenix sidecar built on whatsmeow.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net/http"
	"os"
	"os/exec"
	"os/signal"
	"strings"
	"syscall"
	"time"

	_ "github.com/mattn/go-sqlite3"
	"github.com/mdp/qrterminal/v3"
	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/store/sqlstore"
	"go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
	waLog "go.mau.fi/whatsmeow/util/log"
)

func main() {
	cmd := "serve"
	if len(os.Args) > 1 {
		cmd = os.Args[1]
	}
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	var err error
	switch cmd {
	case "link":
		err = runLink(ctx)
	case "groups":
		err = runGroups(ctx)
	case "serve":
		err = runServe(ctx)
	default:
		err = fmt.Errorf("unknown command %q (use link, groups or serve)", cmd)
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "error:", err)
		os.Exit(1)
	}
}

func envOr(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}

func newClient(ctx context.Context) (*whatsmeow.Client, error) {
	dbLog := waLog.Stdout("db", "INFO", true)
	dsn := "file:" + envOr("DB_PATH", "/data/wa.db") + "?_foreign_keys=on"
	container, err := sqlstore.New(ctx, "sqlite3", dsn, dbLog)
	if err != nil {
		return nil, fmt.Errorf("open store: %w", err)
	}
	device, err := container.GetFirstDevice(ctx)
	if err != nil {
		return nil, fmt.Errorf("load device: %w", err)
	}
	client := whatsmeow.NewClient(device, waLog.Stdout("wa", "INFO", true))
	client.AddEventHandler(func(evt any) {
		if lo, ok := evt.(*events.LoggedOut); ok {
			fmt.Fprintf(os.Stderr, "logged out by WhatsApp (on_connect=%v reason=%v); session deleted\n", lo.OnConnect, lo.Reason)
		}
	})
	return client, nil
}

func signalOnce(ch chan struct{}) {
	select {
	case ch <- struct{}{}:
	default:
	}
}

func runLink(ctx context.Context) error {
	client, err := newClient(ctx)
	if err != nil {
		return err
	}
	if client.Store.ID != nil {
		fmt.Println("already linked as", client.Store.ID.String())
		return nil
	}
	qrChan, err := client.GetQRChannel(ctx)
	if err != nil {
		return err
	}
	// After pairing, the server restarts the stream and the new companion must log in and
	// finish its first sync. Disconnecting before that leaves it half-registered and the phone
	// drops it, so wait for Connected + OfflineSyncCompleted before returning.
	connected := make(chan struct{}, 1)
	synced := make(chan struct{}, 1)
	client.AddEventHandler(func(evt any) {
		switch evt.(type) {
		case *events.Connected:
			signalOnce(connected)
		case *events.OfflineSyncCompleted:
			signalOnce(synced)
		}
	})
	if err := client.Connect(); err != nil {
		return err
	}
	defer client.Disconnect()
	// PAIR_PHONE (digits with country code, e.g. 5591...) switches to pairing-code linking:
	// WhatsApp > Linked devices > Link with phone number instead.
	phone := os.Getenv("PAIR_PHONE")
	codeShown := false
	for item := range qrChan {
		switch item.Event {
		case "code":
			if phone != "" {
				if codeShown {
					continue
				}
				code, err := client.PairPhone(ctx, phone, true, whatsmeow.PairClientChrome, "Chrome (Linux)")
				if err != nil {
					return fmt.Errorf("request pairing code: %w", err)
				}
				fmt.Println("Pairing code (WhatsApp > Linked devices > Link with phone number instead):", code)
				codeShown = true
				continue
			}
			fmt.Println("Scan this QR in WhatsApp > Linked devices:")
			qrterminal.GenerateHalfBlock(item.Code, qrterminal.L, os.Stdout)
		case "success":
			fmt.Println("paired; waiting for login to complete...")
			select {
			case <-connected:
			case <-time.After(60 * time.Second):
				return errors.New("paired but login did not complete within 60s; check Linked devices on the phone")
			}
			select {
			case <-synced:
			case <-time.After(60 * time.Second):
				fmt.Println("initial sync not confirmed within 60s; session is stored, continuing")
			}
			fmt.Println("linked successfully")
			return nil
		default:
			return fmt.Errorf("pairing failed: %s", item.Event)
		}
	}
	return errors.New("pairing aborted")
}

// connectAndWait connects and blocks until the client reports Connected (or ctx/timeout ends).
func connectAndWait(ctx context.Context, client *whatsmeow.Client) error {
	ready := make(chan struct{}, 1)
	client.AddEventHandler(func(evt any) {
		if _, ok := evt.(*events.Connected); ok {
			select {
			case ready <- struct{}{}:
			default:
			}
		}
	})
	if err := client.Connect(); err != nil {
		return err
	}
	select {
	case <-ready:
		return nil
	case <-time.After(30 * time.Second):
		return errors.New("timed out waiting for connection")
	case <-ctx.Done():
		return ctx.Err()
	}
}

func requireLinked(client *whatsmeow.Client) error {
	if client.Store.ID == nil {
		return errors.New("not linked: run `wa-bridge link` first")
	}
	return nil
}

func runGroups(ctx context.Context) error {
	client, err := newClient(ctx)
	if err != nil {
		return err
	}
	if err := requireLinked(client); err != nil {
		return err
	}
	if err := connectAndWait(ctx, client); err != nil {
		return err
	}
	defer client.Disconnect()

	groups, err := client.GetJoinedGroups(ctx)
	if err != nil {
		return err
	}
	own := map[string]bool{client.Store.ID.User: true}
	if lid := client.Store.GetLID(); !lid.IsEmpty() {
		own[lid.User] = true
	}
	for _, g := range groups {
		fmt.Printf("%s\t%s\t%d\t%t\n", g.JID, g.Name, len(g.Participants), botIsAdmin(g, own))
	}
	return nil
}

func botIsAdmin(g *types.GroupInfo, own map[string]bool) bool {
	for _, p := range g.Participants {
		if !p.IsAdmin && !p.IsSuperAdmin {
			continue
		}
		if own[p.JID.User] || own[p.LID.User] || own[p.PhoneNumber.User] {
			return true
		}
	}
	return false
}

func runServe(ctx context.Context) error {
	phoenixURL := strings.TrimRight(os.Getenv("PHOENIX_URL"), "/")
	secret := os.Getenv("BRIDGE_SECRET")
	if phoenixURL == "" {
		return errors.New("PHOENIX_URL is required")
	}
	if secret == "" {
		return errors.New("BRIDGE_SECRET is required")
	}
	watch, err := parseWatchGroups(os.Getenv("WATCH_GROUPS"))
	if err != nil {
		return fmt.Errorf("WATCH_GROUPS: %w", err)
	}

	client, err := newClient(ctx)
	if err != nil {
		return err
	}
	if err := requireLinked(client); err != nil {
		return err
	}

	b := &bridge{
		watch:  watch,
		fwd:    newForwarder(phoenixURL, secret),
		admins: newAdminCache(client.GetGroupInfo),
		pnForLID: func(ctx context.Context, lid types.JID) (types.JID, error) {
			return client.Store.LIDs.GetPNForLID(ctx, lid)
		},
		download: client.Download,
		slice:    animatedSlicer(),
		ctx:      ctx,
	}
	client.AddEventHandler(b.handleEvent)
	if err := client.Connect(); err != nil {
		return err
	}

	api := &apiServer{
		secret: secret,
		watch:  watch,
		acts:   waActions{client},
		health: func() (bool, bool) { return client.IsConnected(), client.IsLoggedIn() },
		now:    time.Now,

		replays: newReplayCache(),
	}
	srv := &http.Server{
		Addr:              envOr("LISTEN_ADDR", ":8090"),
		Handler:           api.routes(),
		ReadHeaderTimeout: 10 * time.Second,
	}
	errCh := make(chan error, 1)
	go func() { errCh <- srv.ListenAndServe() }()
	log.Printf("serving on %s, watching %d group(s)", srv.Addr, len(watch))

	select {
	case err = <-errCh:
	case <-ctx.Done():
		log.Print("shutting down")
		shutCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		err = srv.Shutdown(shutCtx)
	}
	client.Disconnect()
	if errors.Is(err, http.ErrServerClosed) {
		return nil
	}
	return err
}

type bridge struct {
	watch  map[types.JID]bool
	fwd    *forwarder
	admins *adminCache
	// pnForLID resolves a LID to a phone-number JID from the local store.
	pnForLID func(context.Context, types.JID) (types.JID, error)
	download downloader      // nil disables media forwarding
	slice    frameSlicer     // nil disables animated media (no ffmpeg)
	ctx      context.Context // cancelled on shutdown; aborts forward retries
}

func (b *bridge) handleEvent(evt any) {
	switch e := evt.(type) {
	case *events.Message:
		b.handleMessage(e)
	case *events.GroupInfo:
		b.admins.invalidate(e.JID)
	case *events.LoggedOut:
		log.Printf("LOGGED OUT of WhatsApp (on_connect=%t reason=%v): re-run `wa-bridge link`", e.OnConnect, e.Reason)
	case *events.Connected:
		log.Print("connected to WhatsApp")
	case *events.Disconnected:
		log.Print("disconnected from WhatsApp (auto-reconnect)")
	}
}

func (b *bridge) handleMessage(e *events.Message) {
	if !e.Info.IsGroup || !b.watch[e.Info.Chat] || e.Info.IsFromMe {
		return
	}
	// Never block the whatsmeow event loop.
	// ponytail: one goroutine per message, unbounded; add a worker pool if volume demands.
	go func() {
		msg, ok := b.build(b.ctx, e)
		if !ok {
			return
		}
		body, err := json.Marshal(msg)
		if err != nil {
			log.Printf("marshal %s: %v", msg.ID, err)
			return
		}
		b.fwd.send(b.ctx, msg.ID, body)
	}()
}

// build turns a whatsmeow message event into the Phoenix payload. ok is false
// when the event carries nothing to moderate. For edits, the payload carries
// the edited content under the ORIGINAL message id (the edit's protocol
// message key), with Edited set.
func (b *bridge) build(ctx context.Context, e *events.Message) (msg inboundMessage, ok bool) {
	id, content := e.Info.ID, e.Message
	if e.IsEdit {
		pm := e.Message.GetProtocolMessage()
		id, content = pm.GetKey().GetID(), pm.GetEditedMessage()
		if id == "" || content == nil {
			log.Printf("edit %s: original id or edited content missing, not forwarded", e.Info.ID)
			return msg, false
		}
	}
	kind, text, ok := extract(content)
	if !ok {
		return msg, false
	}
	var media []inboundMedia
	if !e.IsEdit {
		media = fetchMedia(ctx, id, content, b.download, b.slice)
	}
	return inboundMessage{
		ID:            id,
		GroupJID:      e.Info.Chat.String(),
		SenderJID:     e.Info.Sender.ToNonAD().String(),
		SenderPhone:   resolvePhone(ctx, e.Info.Sender, e.Info.SenderAlt, b.pnForLID),
		SenderName:    e.Info.PushName,
		SenderIsAdmin: b.admins.isAdmin(ctx, e.Info.Chat, e.Info.Sender, e.Info.SenderAlt),
		Kind:          kind,
		Text:          text,
		SentAt:        e.Info.Timestamp.UTC().Format(time.RFC3339),
		Edited:        e.IsEdit,
		Media:         media,
	}, true
}

// animatedSlicer slices animated media into stills: WebP in pure Go, GIF and mp4 with ffmpeg
// ($FFMPEG_PATH, default "ffmpeg"). Without ffmpeg only WebP works; the rest is forwarded
// without media.
func animatedSlicer() frameSlicer {
	path := envOr("FFMPEG_PATH", "ffmpeg")
	var viaFFmpeg frameSlicer
	if resolved, err := exec.LookPath(path); err != nil {
		log.Printf("ffmpeg not found (%q): animated GIFs are forwarded without media", path)
	} else {
		viaFFmpeg = newFFmpegSlicer(resolved).slice
	}
	return func(ctx context.Context, data []byte, ext string) ([][]byte, error) {
		switch {
		case ext == "webp":
			return webpFrames(ctx, data, ext)
		case viaFFmpeg == nil:
			return nil, errors.New("no ffmpeg")
		default:
			return viaFFmpeg(ctx, data, ext)
		}
	}
}
