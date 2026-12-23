# station — an Icecast 2.4.4 server in Erlang/OTP plus program, a source
# client that streams a music directory into it.
#
# Multi-stage: the builder assembles the release, the runtime carries
# only the release, ffmpeg/ffprobe (program decodes with them) and the
# station config bind-mounted by the compose stack.
FROM erlang:27-alpine AS builder

WORKDIR /build
# No external deps; erlang:27-alpine already has rebar3.
COPY . .
RUN rebar3 as prod release

FROM erlang:27-alpine AS runtime

RUN apk --no-cache add --quiet bash curl ffmpeg && \
    addgroup -S -g 10001 station && \
    adduser -S -D -u 10001 -G station -h /home/station station

WORKDIR /opt/station
COPY --from=builder /build/_build/prod/rel/station/ ./

ENV HOME=/home/station \
    ERL_EPMD_ADDRESS=127.0.0.1 \
    ERL_CRASH_DUMP=/tmp/erl_crash.dump
USER station
EXPOSE 8000
CMD ["/opt/station/bin/station", "foreground"]
