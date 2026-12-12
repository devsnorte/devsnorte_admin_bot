defmodule DevsnorteAdminBot.DataCase do
  @moduledoc """
  Database tests run in the SQL sandbox and roll back after each test.
  Use `async: false` for writes because SQLite allows only one writer at a time.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      unquote(oban_testing())
      alias DevsnorteAdminBot.Repo

      import Ecto
      import Ecto.Changeset
      import Ecto.Query
      import DevsnorteAdminBot.DataCase
    end
  end

  setup tags do
    DevsnorteAdminBot.DataCase.setup_sandbox(tags)
    :ok
  end

  @doc """
  `use Oban.Testing` driven by `config :devsnorte_admin_bot, Oban`, the single source of
  truth. Oban.Testing builds its own config, so it needs the engine and notifier explicitly.
  """
  def oban_testing do
    opts =
      :devsnorte_admin_bot
      |> Application.fetch_env!(Oban)
      |> Keyword.take([:repo, :engine, :notifier])

    quote do
      use Oban.Testing, unquote(opts)
    end
  end

  @doc """
  Sets up the sandbox based on the test tags.
  """
  def setup_sandbox(tags) do
    pid = Ecto.Adapters.SQL.Sandbox.start_owner!(DevsnorteAdminBot.Repo, shared: not tags[:async])
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)
  end

  @doc """
  A helper that transforms changeset errors into a map of messages.

      assert {:error, changeset} = Accounts.create_user(%{password: "short"})
      assert "password is too short" in errors_on(changeset).password
      assert %{password: ["password is too short"]} = errors_on(changeset)

  """
  def errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
  end
end
