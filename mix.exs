defmodule Turbovec.MixProject do
  use Mix.Project

  @version "0.1.0"
  @source_url "https://github.com/youfun/turbovec_ex"

  def project do
    [
      app: :turbovec,
      version: @version,
      elixir: "~> 1.17",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      description: "Elixir NIF bindings for turbovec (TurboQuant vector index)",
      source_url: @source_url,
      homepage_url: @source_url,
      package: package(),
      docs: [
        main: "readme",
        extras: ["README.md", "PLAN.md"],
        source_url: @source_url
      ]
    ]
  end

  def application do
    [
      extra_applications: [:logger]
    ]
  end

  defp deps do
    [
      {:rustler_precompiled, "~> 0.8"},
      # Required until Hex precompiled artifacts ship; git installs compile the NIF.
      {:rustler, "~> 0.38"},
      {:nx, "~> 0.9", optional: true},
      {:ex_doc, "~> 0.38", only: :dev, runtime: false}
    ]
  end

  defp package do
    [
      licenses: ["MIT"],
      links: %{
        "GitHub" => @source_url,
        "Upstream turbovec" => "https://github.com/RyanCodrai/turbovec",
        "TurboQuant paper" => "https://arxiv.org/abs/2504.19874"
      },
      files:
        ~w(lib native/turbovec_nif/src native/turbovec_nif/Cargo.toml native/turbovec_nif/.cargo checksum-*.exs mix.exs README.md PLAN.md LICENSE .formatter.exs)
    ]
  end
end
