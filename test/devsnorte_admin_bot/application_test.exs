defmodule DevsnorteAdminBot.ApplicationTest do
  use ExUnit.Case, async: true

  test "PubSub starts before Oban, so a job broadcasting on startup finds it" do
    # which_children/1 lists children in reverse start order.
    ids = Supervisor.which_children(DevsnorteAdminBot.Supervisor) |> Enum.map(&elem(&1, 0))
    index = &Enum.find_index(ids, fn id -> id == &1 end)

    assert index.(Phoenix.PubSub.Supervisor) > index.(Oban)
  end
end
