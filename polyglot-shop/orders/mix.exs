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
      deps: deps()
    ]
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
