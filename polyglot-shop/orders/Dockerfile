# Built by playground.sh (heals-dev/cookbooks) from its staging context:
# cookbooks/polyglot-shop/orders next to app/libs and app/patients/patient_zero
# (heals-dev/app), the layout its mix.exs path deps expect. The same image
# family as heals-dev/app's CI (tools/ci-container.sh): Debian 13, OTP 28, OpenSSL 3.5, which
# the probe needs for ML-KEM-1024.
FROM elixir:1.20.5-otp-28 AS build
ENV MIX_ENV=prod
RUN mix local.hex --force && mix local.rebar --force
COPY app/libs /src/app/libs
COPY app/patients/patient_zero /src/app/patients/patient_zero
COPY cookbooks/polyglot-shop/orders /src/cookbooks/polyglot-shop/orders
WORKDIR /src/cookbooks/polyglot-shop/orders
RUN mix deps.get --only prod && mix release

FROM debian:trixie-slim
RUN apt-get update && apt-get install -y --no-install-recommends libssl3t64 libncurses6 libstdc++6 locales ca-certificates \
    && rm -rf /var/lib/apt/lists/*
ENV LANG=C.UTF-8 HOME=/tmp
COPY --from=build --chown=65532:65532 /src/cookbooks/polyglot-shop/orders/_build/prod/rel/orders /srv/orders
USER 65532:65532
EXPOSE 8080
ENTRYPOINT ["/srv/orders/bin/orders", "start"]
