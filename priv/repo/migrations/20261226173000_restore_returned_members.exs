defmodule DevsnorteAdminBot.Repo.Migrations.RestoreReturnedMembers do
  use Ecto.Migration

  # Messages now clear a removal as they arrive (`Membership.restore/3`). This does the same
  # for members who already posted in a group after being removed from it.
  def up do
    execute("""
    UPDATE members SET status = 'active', removed_at = NULL
    WHERE id IN (
      SELECT s.member_id FROM memberships s
      JOIN messages m ON m.member_id = s.member_id AND m.group_jid = s.group_jid
      WHERE datetime(m.sent_at) > datetime(s.removed_at)
    )
    """)

    execute("""
    UPDATE memberships SET removed_at = NULL
    WHERE EXISTS (
      SELECT 1 FROM messages m
      WHERE m.member_id = memberships.member_id AND m.group_jid = memberships.group_jid
        AND datetime(m.sent_at) > datetime(memberships.removed_at)
    )
    """)
  end

  # Nothing to undo: older code reads this state correctly, and `actions` keeps each removal.
  def down, do: :ok
end
