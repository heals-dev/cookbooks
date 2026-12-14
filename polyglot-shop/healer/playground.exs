# The healer for the polyglot playground from source (HEALS_FROM_SOURCE=1).
# playground.sh (heals-dev/cookbooks) runs it in apps/healer as
# `mix run --no-start <this file>`: the config (config.exs, runtime.exs and
# the environment the script sets) is loaded, the healer starts and reads
# the shop's signed policy file (HEALS_POLICY_FILE: policy.json next to this
# file, signed by the playground's policy key), and this file logs each
# probe session as it opens or closes, with the principal its certificate
# proved. By default the playground runs the released healer instead, on
# the same policy file.
require Logger

{:ok, _} = Application.ensure_all_started(:healer)

link = Application.get_env(:healer, :probe_link)

policy =
  case Healer.Healing.PolicyFile.loaded() do
    nil -> "none (no HEALS_POLICY_FILE)"
    p -> "#{p[:file]} sha256 #{String.slice(to_string(p[:sha256]), 0, 12)}"
  end

Logger.info(
  "playground: healer up on #{:inet.ntoa(link[:ip])}:#{link[:port]}, " <>
    "tls: #{link[:tls] != nil}, policy: #{policy}, runbooks: " <>
    Enum.map_join(Application.get_env(:healer, :runbooks, []), ", ", &(&1[:name] || &1["name"]))
)

# Probe sessions as they come and go, by the principal each certificate
# proved: "patient:<name>" or "probe:<id>" over mutual TLS; a plaintext
# loopback probe would show as "loopback:<name>".
sessions = fn ->
  Healer.SessionRegistry
  |> Registry.select([{{:"$1", :_, :"$2"}, [], [{{:"$1", :"$2"}}]}])
  |> MapSet.new(fn {patient, m} ->
    {patient, m.principal, m.probe_kind, Enum.sort(m.remedies), m.session_id}
  end)
end

# A probe's Hello names its kind and remedies and the patient, so they are
# logged quoted and cut short: a newline in one can't forge a session line.
q = fn value -> value |> to_string() |> String.slice(0, 100) |> inspect() end

watch = fn watch, seen ->
  Process.sleep(1_000)
  now = sessions.()

  for {patient, principal, kind, remedies, id} <- MapSet.difference(now, seen) do
    Logger.info(
      "playground: session up patient=#{q.(patient)} principal=#{q.(principal)} probe=#{q.(kind)} " <>
        "remedies=#{q.(Enum.join(Enum.take(remedies, 20), ","))} session=#{q.(String.slice(id, 0, 8))}"
    )
  end

  for {patient, principal, _, _, id} <- MapSet.difference(seen, now) do
    Logger.info(
      "playground: session down patient=#{q.(patient)} principal=#{q.(principal)} session=#{q.(String.slice(id, 0, 8))}"
    )
  end

  watch.(watch, now)
end

watch.(watch, MapSet.new())
