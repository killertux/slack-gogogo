defmodule SlackGoGoGo.MixProject do
  use Mix.Project

  def project do
    [
      app: :slack_go_go_go,
      version: "0.1.0",
      elixir: "~> 1.17",
      start_permanent: Mix.env() == :prod,
      dialyzer: [plt_add_apps: [:mix], flags: [:error_handling, :underspecs]],
      elixirc_paths: elixirc_paths(Mix.env()),
      deps: deps()
    ]
  end

  # Run "mix help compile.app" to learn about applications.
  def application do
    [
      extra_applications: [:logger],
      mod: {SlackGoGoGo.Application, []}
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/slack_go_go_go/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Run "mix help deps" to learn about dependencies.
  defp deps do
    [
      # runtime
      {:req, "~> 0.7"},
      {:jason, "~> 1.4"},
      {:quantum, "~> 3.5"},
      {:nimble_options, "~> 1.1"},
      {:dotenvy, "~> 1.1"},
      # dev / test only
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev], runtime: false},
      {:stream_data, "~> 1.4", only: :test},
      # Req.Test (used by the client tests) runs on Plug.Conn.
      {:plug, "~> 1.0", only: :test, runtime: false}
    ]
  end
end
