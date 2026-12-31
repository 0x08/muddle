# Muddle

A configurable multi-user dungeon, played in a web browser.

## Run it

With Docker:

    docker compose up --build -d

Then open http://localhost:8090. Accounts and the world are kept in a Docker
volume called `muddle`, so they survive updates and `docker compose down` (but
not `docker compose down -v`).

This plays the tiny world in `config/example.yaml`. To play another one, put its
path in a file `.env` in this directory, and run the command again:

    MUDDLE_WORLD=../my-world/world.yaml

After changing a world, run `docker compose restart`.

With plain `docker run`, add `-v muddle:/data` yourself: without it, everything
is lost along with the container.

Or directly, with the Ruby version in `.ruby-version`:

    bundle install
    MUDDLE_CONFIG=config/example.yaml bin/muddle

Then open http://localhost:8080. Run the tests with `bundle exec rake`.

### On the internet

Passwords need HTTPS as soon as other people play. On a server with a domain
name pointing to it, and with ports 80 and 443 open, create a file `.env` in
this directory:

    COMPOSE_FILE=compose.yaml:compose.https.yaml
    MUDDLE_DOMAIN=muddle.example.org

All `docker compose` commands then include HTTPS, starting with:

    docker compose up --build -d

This puts [Caddy](https://caddyserver.com) in front of the game, which takes
care of the certificate. The game itself no longer has a port of its own then.

## Settings

| Variable             | Default                   |                              |
|----------------------|---------------------------|------------------------------|
| `MUDDLE_CONFIG`      | `/etc/muddle/muddle.yaml` | the world to play, or a directory with several |
| `MUDDLE_STATE`       | none (image: `/data/state.yaml`) | where to save the world |
| `MUDDLE_HOST`        | `0.0.0.0`                 | address to listen on         |
| `PORT`               | `8080`                    | port to listen on            |
| `MUDDLE_MAX_PLAYERS` | `100`                     | players in each world at once |
| `MUDDLE_MAX_ACCOUNTS` | `1000`                   | `0` stops new accounts, existing ones keep working |
| `MUDDLE_BEHIND_PROXY` | `false`                  | `true` if people can only connect through a proxy that sets `X-Forwarded-For` |

## Make your own world

A world is a YAML file with `locations`, `items` and `npcs`. Start with a copy of
`config/example.yaml`, which has a bit of everything. Everyone is free to make
their own; no programming needed. If there's a mistake in it, the game doesn't
start and tells you what's wrong.

    id: garden
    name: "The old garden"
    summary: "A short walk for beginners."

`name` and `summary` are what players see. Their progress is saved under the
`id`, so don't change that once people play. By default it's the name of the
file, or of its directory if the file is called `world.yaml`.

New players appear in the location named by the optional
`start` key, or else in the first one.

### Getting around

    to: { n: north_beach, s: south_beach }

Exits have a direction: `n`, `e`, `s`, `w`, `ne`, `se`, `sw`, `nw`, `u` or `d`.
Players see it behind the exit and can type it to go there. Each location lists
its own exits, so remember the way back. Exits without a direction can be given
as a list instead: `to: [cave]`.

NPCs walk around everywhere, unless they have `roams: false` or a list of the
locations they stay in.

Some places are harder to get into:

- In a location with `dark: true` nobody can see anything, unless somebody
  there has a light.
- `locked: { e: shed_key }` closes the exit to the east for people who don't
  carry the key to the shed. Any item can be a key. Locks work in one direction only, so
  nobody gets locked in. NPCs never go through them.

### Items

| `type`   | setting      |                                                    |
|----------|--------------|----------------------------------------------------|
| `weapon` | `damage`     | added to every blow; the best one counts           |
| `armor`  | `protection` | taken off every blow, down to 1; the best one counts |
| `food`   | `heals`      | gone after use                                     |
| `light`  |              | works for everyone in the same location            |
| none     |              | a key, or something for a quest                    |

### Quests

NPCs can want an item (`wants`), and items can do something when used in a
location (`uses`):

    npcs:
      gnome:
        wants:
          mushroom:
            says: "Just what I needed. Take this."
            gives: [shed_key]
    locations:
      clearing:
        uses:
          matches:
            phrases: ["light bonfire"]
            text: "You light the bonfire."
            gives: [marshmallow]
            takes: true
            once: true
            title: "who lit the bonfire"
            announces: "{player} has lit the bonfire!"

Both accept the same settings. `takes` is whether the item is gone afterwards,
which is the default for `wants` only. With `once`, every player can do it one
time. `title` is shown behind the player's name in `who`. In `uses`, `phrases` are
other things that players can type instead of `use matches`.

Locations, items, NPCs, `wants` and `uses` can have a `note`, which players find
in their `journal` after they've seen, found, talked to or done it.

NPCs can say other things to players who have given or used something, and places
can look different to them. The last one that applies counts:

    npcs:
      gnome:
        says: ["I'm hungry."]
        says_after:
          npc/gnome/mushroom: ["That was delicious."]
          location/clearing/matches: ["It burns!"]
    locations:
      square:
        description: "The shutters are closed."
        description_after:
          location/clearing/matches: "The shutters are open."

`description_after` works for NPCs too. `item/<item>` stands for carrying something.

### Doing things and going places

`actions` are things people can do in a location without an item, and `enter` is
what happens to those who come there. They have a name of your choice, and
accept the same settings as `uses`:

    locations:
      pond:
        actions:
          swim:
            phrases: ["swim", "dive"]  # the name itself by default
            text: "The cold water does you good."
            heals: 5
        enter:
          slip:
            from: [garden]             # only for those who come from there
            unless: item/boots         # and don't have these
            text: "You slip and slide all the way down."
            damage: 3
            to: ditch

For `enter`, `text` is optional. These work for `uses` and `wants` as well:

- `heals` and `damage` change somebody's health. If there's none left, they wake
  up in the start location, like after a fight.
- `to` is where they end up. People don't see a location that they're sent away
  from as soon as they enter it.
- `if` and `unless` are conditions: something that people did, such as
  `npc/gnome/mushroom` or `location/pond/swim`, or an item that they carry, such
  as `item/boots`. Both can be lists; people must meet all of `if`, and none of
  `unless`.
- `score` is what their treasures must be worth, see below.
- `otherwise` is the text for people who don't meet the conditions. In `enter`,
  nothing happens to them.

If the same phrase belongs to several things in a location, the first one of
which people meet the conditions happens.

### Exits

    locations:
      garden:
        to: { e: shed, s: pond }
        locked: { e: [shed_key, crowbar] }
        to_after:
          location/garden/dig: { d: tunnel }
          item/boots: { s: null }

`locked` exits need an item, or one of a list. With `to_after`, exits change for
people who did or carry something: they get new ones, other ones in the same
direction, or lose them (`null`). NPCs don't use locked or changed exits.

The log has a warning for every exit that doesn't lead back the way it came. For
a world full of those, set `check_ways_back: false` at the top level.

### Treasure

Items with a `value` are treasures, and `score` tells people what theirs are
worth. Each counts once, as long as they carry it. In a location with
`treasury: true`, they can `drop` treasures to keep their value forever.

### Talking

NPCs answer people who `talk` to them if they have a list of lines, `says`.
Everyone hears those in order, starting at the first. The optional top-level
`story` is told to new characters. `hint` is shown when somebody starts to play,
until they have more than one note in their journal: tell them what to try first.

These top-level settings determine the pace:

    heal_seconds: 10       # to regain one hitpoint outside fights
    roam_seconds: [20, 60] # the shortest and longest time NPCs stay somewhere

### Fights

NPCs with `aggressive: true` attack players a few seconds after they see them,
and those with `follows: true` go after players who run away. They stop at safe
locations and locked exits, and then find their way home.

Every blow does 1 or 2 damage, plus the `damage` of the attacker's best weapon
or, for NPCs, their own `damage`. A quarter of them miss. Fights end when
somebody is defeated, walks away or loses their connection, and health returns
slowly after that.

- Defeated NPCs return to where they started after `respawn` seconds (120).
- Defeated players wake up in the start location. With a chance of
  `item_loss_chance` (0.1) they lose a random item, which stays behind where
  they fell.
- Defeated NPCs can leave items behind: `drops: { rum_bottle: 0.5 }` gives a
  bottle half of the time. If nobody takes it, it disappears after its `respawn`
  time or else 300 seconds.
- NPCs that defeat a player recover at once, unless somebody else is still
  fighting them.
- `aggressive_unless` makes an aggressive NPC leave some people alone, for example
  `aggressive_unless: [item/uniform]`. It accepts the same as `unless` above.
- `pvp: true` lets players attack each other.
- Nobody can fight in a location with `safe: true`, which is a good idea for the
  start location.

`pvp` and `item_loss_chance` go at the top level of the world file.

### Items that come back

An item with `respawn: 300` reappears in its place 300 seconds after somebody
takes it. Taken ones that are left lying around disappear after the same time.
Without `respawn` an item is unique: whoever has it, keeps it.

With `limit: 2`, nobody can pick up more than two of an item, so that they don't
stock up on food by waiting next to it.

## Several worlds

If `MUDDLE_CONFIG` (or `MUDDLE_WORLD` with Docker Compose) is a directory, all
worlds in it are played at the same time:

- `<any name>/world.yaml` for every world, or
- if there are none of those, all files `*.yaml` in the directory itself.

People choose a world in the list below the logo, before or while they play. A character has the same name everywhere, but starts anew in
each world: what it carries, its journal and its title stay behind until it
comes back. Players in different worlds don't see each other.

If there's a mistake in one of several worlds, that one is left out and the log
says why. What was saved of it is kept until it's back.

## Accounts

People create an account the first time they connect. An account has up to 5
characters, of which one can play at a time; logging in somewhere else ends the
earlier connection. Characters keep their belongings and their place in the
world, and can be renamed from the menu. "Switch character" goes there, and so does typing
`quit` or `switch`.
The menu is also where people change their password.

At most 5 accounts a day can be created from one IP address, or from one /64
network for IPv6.

### Managing the game

    docker compose exec muddle bin/muddle-admin <action>

| Action                     |                                                      |
|----------------------------|------------------------------------------------------|
| `accounts`                 | list all accounts and how far their characters got   |
| `reset-password <account>` | give somebody a new password, and end their session  |
| `block <account>`          | throw somebody out, and don't let them log in again  |
| `unblock <account>`        | let them log in again                                |
| `delete <account>`         | delete an account with all of its characters         |
| `bugs`                     | read what players reported with the command `bug`    |
| `close-bug <number>`       | remove a report from the list                        |

The time played stops counting when somebody does nothing for five minutes.
"At least" means that part of it was before this was kept.

A blocked or deleted person can still create another account, unless
`MUDDLE_MAX_ACCOUNTS` is `0`.

## The saved world

With `MUDDLE_STATE` set, everything is saved there every 10 seconds, when
stopping and whenever an account changes: accounts, characters, and where
everyone and everything is. Browsers reconnect by themselves after a restart.

Passwords are stored as salted scrypt hashes and sessions as digests, so
neither can be read from the file. Still keep it private: weak passwords can be
guessed from their hash.

Everything about a world is saved under its `id`. The game refuses to start if
it knows none of the saved worlds, or if a world with the same `id` has become
an entirely different one, because everybody would lose their belongings.

A file from before several worlds were possible is converted at the start, after
a backup. Older versions of the game can't read the new file: to go back to one,
also go back to that backup.

You can change the world file between restarts: new things appear, removed
things disappear, and the rest stays where it was. To reset the
world but keep the accounts, stop the server and remove it from `worlds` in
the state file.

### Backups

Once a day, and when the server starts, the state file is copied to the
directory `backups` next to it. Copies are kept for 14 days. They're on the same
disk, so also copy them to another machine now and then:

    docker compose cp muddle:/data/backups ./somewhere-safe

To go back to one of them:

    docker compose stop
    docker compose run --rm muddle ls /data/backups
    docker compose run --rm muddle cp /data/backups/2026-12-27T093000.yaml /data/state.yaml
    docker compose start

## Running it on k3s

`k8s` has everything for a server with [k3s](https://k3s.io), which comes with
Traefik. The domain name must point to the server, with ports 80 and 443 open.

1. Once per cluster: install [cert-manager](https://cert-manager.io) for the
   certificates, unless you already have it, and let Traefik see the addresses
   of visitors. First put your own email address in `k8s/cluster/letsencrypt.yaml`.

       kubectl apply -f https://github.com/cert-manager/cert-manager/releases/latest/download/cert-manager.yaml
       kubectl -n cert-manager rollout status deploy/cert-manager-webhook
       kubectl apply -f k8s/cluster

2. Load your worlds into the cluster, with a `--from-file` for each of them.

       kubectl create namespace muddle
       kubectl -n muddle create configmap worlds --from-file=my-world.yaml

3. Put your own domain name in `k8s/ingress.yaml` (twice), and then:

       kubectl apply -k k8s

GitHub builds the image after every push to `master` that passes the tests. To
update to the latest one, which takes the game down for a few seconds:

    kubectl -n muddle rollout restart deploy/muddle

The commands from above are slightly different here:

    kubectl -n muddle exec deploy/muddle -- bin/muddle-admin accounts
    kubectl -n muddle exec deploy/muddle -- tar c -C /data backups > backups.tar

To go back to a backup, stop the game, copy the backup on the server itself, and
start the game again:

    kubectl -n muddle scale deploy/muddle --replicas=0
    sudo sh -c 'cd /var/lib/rancher/k3s/storage/*_muddle_data && ls backups'
    sudo sh -c 'cd /var/lib/rancher/k3s/storage/*_muddle_data && cp backups/2026-12-27T093000.yaml state.yaml'
    kubectl -n muddle scale deploy/muddle --replicas=1

Never run more than one replica: a second one would be a separate world that
overwrites the same file.
