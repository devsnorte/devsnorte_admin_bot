defmodule DevsnorteAdminBot.Audit do
  alias DevsnorteAdminBot.Repo

  def record(actor, event, target) do
    Repo.insert_all("audit_events", [
      %{
        actor: actor,
        event: event,
        target: to_string(target),
        inserted_at: DateTime.utc_now(:second)
      }
    ])

    :ok
  end
end
