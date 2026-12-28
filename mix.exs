defmodule LeafAI.MixProject do
  use Mix.Project

  @version "0.1.0"
  @source_url "https://github.com/alexdont/leaf_ai"

  def project do
    [
      app: :leaf_ai,
      version: @version,
      elixir: "~> 1.18",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      name: "LeafAI",
      description:
        "AI writing helper for the Leaf editor: rewrite actions on a paragraph while the writer keeps typing, and a grammar check with underlines and fixes, with any OpenAI-compatible API or phoenix_kit_ai",
      package: package(),
      docs: docs(),
      source_url: @source_url,
      dialyzer: [plt_add_apps: [:mix]],
      aliases: aliases()
    ]
  end

  def application do
    [extra_applications: [:logger]]
  end

  defp aliases do
    [
      quality: ["format", "credo --strict", "dialyzer", "cmd mix test"],
      "quality.ci": ["format --check-formatted", "credo --strict", "dialyzer", "cmd mix test"],
      test: ["test", "test.js"],
      "test.js": &run_js_tests/1
    ]
  end

  # `node --test` over the plugin script, driven through Leaf's own editor
  # (`deps/leaf`). The DOM tests need jsdom (`npm install` here); without it
  # they skip, and say so.
  defp run_js_tests(_args) do
    files = Path.wildcard("test/js/*.test.cjs")

    cond do
      files == [] ->
        Mix.shell().info("[skip] no test/js/*.test.cjs files")

      System.find_executable("node") == nil ->
        Mix.shell().info("[skip] node not found — skipping test/js")

      true ->
        leaf_js = Path.join(Mix.Project.deps_paths()[:leaf], "priv/static/assets/leaf.js")

        {output, status} =
          System.cmd("node", ["--test" | files],
            stderr_to_stdout: true,
            env: [{"LEAF_JS", Path.expand(leaf_js)}]
          )

        IO.puts(output)
        if status != 0, do: Mix.raise("JS tests failed")

        case Regex.run(~r/^# skipped ([1-9]\d*)/m, output) do
          [_, n] ->
            Mix.shell().error(
              "[test.js] #{n} DOM tests were SKIPPED. Run `npm install` in #{File.cwd!()}."
            )

          _ ->
            :ok
        end
    end
  end

  defp deps do
    [
      leaf_dep(),
      {:phoenix_live_view, "~> 1.0"},
      {:req, "~> 0.5"},
      {:ex_doc, "~> 0.34", only: :dev, runtime: false},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false}
    ]
  end

  # `LEAF_PATH=../leaf mix test` runs against a local Leaf checkout.
  defp leaf_dep do
    case System.get_env("LEAF_PATH") do
      nil -> {:leaf, "~> 0.18"}
      path -> {:leaf, path: path, override: true}
    end
  end

  defp package do
    [
      licenses: ["MIT"],
      links: %{"GitHub" => @source_url},
      files: ~w(lib priv/static/assets .formatter.exs mix.exs README.md LICENSE CHANGELOG.md)
    ]
  end

  defp docs do
    [main: "readme", extras: ["README.md", "CHANGELOG.md", "LICENSE"]]
  end
end
