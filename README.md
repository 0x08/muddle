# Muddle

A configurable multi-user dungeon, played in a web browser.

## Run it

With Docker:

    docker build -t muddle .
    docker run --rm -p 8080:8080 muddle

Or directly, with the Ruby version in `.ruby-version`:

    bundle install
    MUDDLE_CONFIG=config/muddle.yaml bin/muddle

Then open http://localhost:8080. Run the tests with `bundle exec rake`.

## Settings

| Variable             | Default                   |                              |
|----------------------|---------------------------|------------------------------|
| `MUDDLE_CONFIG`      | `/etc/muddle/muddle.yaml` | the world to play            |
| `MUDDLE_HOST`        | `0.0.0.0`                 | address to listen on         |
| `PORT`               | `8080`                    | port to listen on            |
| `MUDDLE_MAX_PLAYERS` | `100`                     | players in the world at once |

The world is a YAML file with `locations`, `items` and `npcs`; see
`config/muddle.yaml`. New players appear in the location named by the optional
`start` key, or else in the first one.

## Running it in a cluster

- The world lives in memory, so run exactly **one replica** and use the
  `Recreate` strategy. A restart resets the world; browsers reconnect by
  themselves.
- `GET /healthz` works as liveness and readiness probe.
- The container runs as a non-root user and writes nothing to disk.
- There are no accounts or passwords. Put HTTPS in front with an ingress that
  allows WebSockets on `/ws`.
