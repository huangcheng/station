# station — an Icecast 2.4.4 server in Erlang/OTP plus playout, a source
# client that streams a music directory into it.
#
# Multi-stage: the builder assembles the release, the runtime carries
# only the release, ffmpeg/ffprobe (playout decodes with them) and the
# station config bind-mounted by the compose stack.
FROM erlang:27-alpine AS builder

WORKDIR /build
# No external deps; erlang:27-alpine already has rebar3.
COPY . .
RUN rebar3 as prod release

FROM erlang:27-alpine AS runtime

# Alpine's CDN is slow from here; the Aliyun mirror is what the old stack
# used and is fast.
RUN apk --no-cache --repositories-file /dev/null \
      -X https://mirrors.aliyun.com/alpine/v3.22/main \
      -X https://mirrors.aliyun.com/alpine/v3.22/community \
      add --quiet bash curl ffmpeg && \
    addgroup -S -g 10001 station && \
    adduser -S -D -u 10001 -G station -h /home/station station && \
    mkdir -p /var/cache/playout /var/lib/station/playlists && \
    chown station:station /var/cache/playout /var/lib/station/playlists

WORKDIR /opt/station
COPY --from=builder /build/_build/prod/rel/station/ ./

ENV HOME=/home/station \
    ERL_EPMD_ADDRESS=${STATION_EPMD_ADDRESS:-127.0.0.1} \
    ERL_CRASH_DUMP=/tmp/erl_crash.dump \
    RELX_REPLACE_OS_VARS=1 \
    RELX_OUT_FILE_PATH=/home/station
COPY --chmod=0755 deploy/entrypoint.sh /opt/station/entrypoint.sh
USER station
EXPOSE 8000
ENTRYPOINT ["/opt/station/entrypoint.sh"]
CMD ["/opt/station/bin/station", "foreground"]
