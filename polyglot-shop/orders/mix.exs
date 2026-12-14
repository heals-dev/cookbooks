defmodule Orders.MixProject do
  use Mix.Project

  # The polyglot shop's orders service: patient zero's order pipeline
  # (patients/patient_zero) under the patient name "orders", with the BEAM
  # probe over mutual TLS and an HTTP fault switch. Built as a release by
  # playground.sh (heals-dev/cookbooks); the path deps are heals-dev/app's,
  # checked out next to cookbooks.
  def project do
    [
      app: :orders,
      version: "0.1.0",
      elixir: "~> 1.18",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      releases: [orders: [steps: [:assemble, &no_cookie_argument/1]]]
    ]
  end

  # bin/orders passes the cookie as --cookie (-setcookie) to every node it
  # starts, so `ps` and Tetragon's process events show it. The flag is taken
  # out, as heals-dev/app does for the healer (apps/healer/mix.exs): each
  # node reads the cookie file rel/env.sh.eex makes instead, and the cookie
  # made at build time is removed. A script this doesn't recognise stops the
  # build rather than ship the flag.
  defp no_cookie_argument(release) do
    bin = Path.join([release.path, "bin", to_string(release.name)])

    script =
      bin
      |> File.read!()
      |> String.replace(~r/^[ \t]*--cookie "\$RELEASE_COOKIE" \\\n/m, "")
      |> String.replace(~s(--hidden --cookie "$RELEASE_COOKIE"), "--hidden")

    if script =~ "--cookie", do: Mix.raise("#{bin} still passes --cookie")
    File.write!(bin, script)
    File.rm_rf!(Path.join([release.path, "releases", "COOKIE"]))
    release
  end

  def application do
    # patient_zero is included, never started on its own: its processes run
    # under this app's supervision tree, with this app's probe settings.
    [
      extra_applications: [:logger, :ssl, :inets],
      included_applications: [:patient_zero],
      mod: {Orders.Application, []}
    ]
  end

  defp deps do
    [
      {:heal_probe, path: "../../../app/libs/heal_probe"},
      {:patient_zero, path: "../../../app/patients/patient_zero", runtime: false},
      {:telemetry, "~> 1.3"},
      {:jason, "~> 1.4"}
    ]
  end
end
