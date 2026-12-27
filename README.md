# Muddle

A configurable multi-user dungeon, played in a web browser.

## Run it

With Docker:

    docker build -t muddle .
    docker run --rm -p 8080:8080 -v muddle:/data muddle

Or directly, with the Ruby version in `.ruby-version`:

    bundle install
    MUDDLE_CONFIG=config/muddle.yaml bin/muddle

Then open http://localhost:8080. Run the tests with `bundle exec rake`.

## Settings

| Variable             | Default                   |                              |
|----------------------|---------------------------|------------------------------|
| `MUDDLE_CONFIG`      | `/etc/muddle/muddle.yaml` | the world to play            |
| `MUDDLE_STATE`       | none (image: `/data/state.yaml`) | where to save the world |
| `MUDDLE_HOST`        | `0.0.0.0`                 | address to listen on         |
| `PORT`               | `8080`                    | port to listen on            |
| `MUDDLE_MAX_PLAYERS` | `100`                     | players in the world at once |

The world is a YAML file with `locations`, `items` and `npcs`; see
`config/muddle.yaml`. New players appear in the location named by the optional
`start` key, or else in the first one.

## The saved world

With `MUDDLE_STATE` set, the world is saved there every 10 seconds and when
stopping: who is playing, and where everyone and everything is. After a restart,
players have a minute to reconnect, and their browsers do so by themselves.
Players who leave or don't come back in time drop what they carried.

You can change the world file between restarts: new things appear, removed
things disappear, and the rest stays where it was. Delete the state file to
start afresh.

## Running it in a cluster

- Run exactly **one replica** with the `Recreate` strategy: a second one would
  be a separate world overwriting the same file.
- Mount a persistent volume on `/data`, with `fsGroup: 10001`.
- `GET /healthz` works as liveness and readiness probe.
- The container runs as a non-root user and only writes to `/data`.
- There are no accounts or passwords. Put HTTPS in front with an ingress that
  allows WebSockets on `/ws`.
