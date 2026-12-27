require "digest"
require "logger"
require "securerandom"
require_relative "character/player"

# The game itself. It knows nothing about networking: a "client" is any object
# with deliver(event) and close, where an event is a hash with a :type.
#
# The engine isn't thread safe. Everything must be called from one place, one
# call at a time (see MuddleServer#run_game_loop).
class MuddleEngine
  NAME_PATTERN = /\A\p{L}[\p{L}\p{N}_-]{1,19}\z/
  MAX_COMMAND_LENGTH = 500
  # How long a disconnected player stays in the world, waiting to reconnect.
  LINGER_SECONDS = 60
  ROAM_SECONDS = 5.0..20.0

  HELP = <<~TEXT.freeze
    look (l): look around
    look <something>: take a closer look at something or someone
    go <place>: go somewhere; the name of the place alone works too
    get <item>: pick something up
    drop <item>: put something down
    inventory (i): see what you are carrying
    say <text> (or '...): talk to everyone here
    who: see who is playing
    quit: leave the game
  TEXT

  ALIASES = {
    "l" => "look", "examine" => "look", "x" => "look", "i" => "inventory",
    "inv" => "inventory", "take" => "get", "walk" => "go", "?" => "help",
  }.freeze

  COMMANDS = %w[look go get drop inventory say who help quit].freeze

  def initialize(configuration, max_players: 100, logger: Logger.new($stdout), random: Random.new)
    @configuration = configuration
    @max_players = max_players
    @logger = logger
    @random = random
    @players = {} # id => Player
    @clients = {}.compare_by_identity # client => Player
  end

  def receive(client, message, now)
    player = @clients[client]
    case message["type"]
    when "join" then join(client, message["name"]) unless player
    when "resume" then resume(client, message["token"]) unless player
    when "command" then command(player, message["text"]) if player
    end
  end

  def disconnect(client, now)
    player = @clients.delete(client)
    return if player.nil?
    player.client = nil
    player.disconnected_at = now
    @logger.info("player #{player} disconnected")
  end

  # Move the world forward; called regularly by the game loop.
  def tick(now)
    @configuration.npcs.each_value { |npc| roam(npc, now) }
    @players.values.each do |player|
      next if player.client || now - player.disconnected_at < LINGER_SECONDS
      remove(player, "#{player} fades away.")
    end
  end

  # Everything that can change while playing, as plain hashes and strings.
  def state
    items = {}
    @configuration.locations.each_value do |location|
      location.items.each { |item| items[item.key] = { "location" => location.id } }
    end
    @players.each_value do |player|
      player.inventory.each { |item| items[item.key] = { "player" => player.id } }
    end
    {
      "players" => @players.transform_values { |p| { "name" => p.name, "location" => p.location.id } },
      "npcs" => @configuration.npcs.transform_values { |npc| npc.location.id },
      "items" => items,
    }
  end

  # Puts a freshly configured world back in a saved state. The configuration
  # may have changed since: whatever no longer exists is skipped, and anything
  # new is left where the configuration puts it.
  def restore(state, now)
    state["players"].each do |id, saved|
      location = @configuration.find_location(saved["location"]) || @configuration.start_location
      player = Player.new(saved["name"], location, id)
      player.disconnected_at = now # they get the usual time to reconnect
      @players[id] = player
    end
    state["npcs"].each do |id, location_id|
      npc = @configuration.npcs[id]
      location = @configuration.find_location(location_id)
      npc.location = location if npc && location
    end
    restore_items(state["items"])
    @logger.info("restored the world with #{@players.length} player(s)")
  end

  def shutdown
    @clients.each_key do |client|
      client.deliver(type: "message", style: "system", text: "The world is restarting. Hold on...")
      client.close
    end
  end

  private

  def restore_items(saved)
    homes = @configuration.locations.values.flat_map { |l| l.items.map { |item| [item.key, [item, l]] } }.to_h
    saved.each do |key, place|
      item, home = homes[key]
      next if item.nil?
      target = @players[place["player"]]&.inventory || @configuration.find_location(place["location"])&.items
      transfer(item, home.items, target) if target
    end
  end

  # Players are known by a digest of their token, so that nobody can take over
  # a player by reading the saved world.
  def player_id(token)
    Digest::SHA256.hexdigest(token.to_s)
  end

  def join(client, name)
    name = name.to_s.scrub("").strip
    if !name.match?(NAME_PATTERN)
      return refuse(client, "invalid_name", "Pick a name of 2 to 20 letters, digits, - or _, starting with a letter.")
    elsif name_taken?(name)
      return refuse(client, "name_taken", "Someone called #{name} is already here.")
    elsif @players.size >= @max_players
      return refuse(client, "full", "The world is full. Try again later.")
    end

    token = SecureRandom.urlsafe_base64(24)
    player = Player.new(name, @configuration.start_location, player_id(token), client)
    @players[player.id] = player
    @clients[client] = player
    @logger.info("player #{player} joined")
    welcome(player, token)
    tell("Welcome, #{player}. Type help to see what you can do.", player, style: "system")
    announce("#{player} appears.", player.location, except: player)
    look(player)
  end

  def resume(client, token)
    player = @players[player_id(token)]
    if player.nil?
      return refuse(client, "unknown_session", "Your session has ended.")
    end
    if (previous = player.client)
      @clients.delete(previous)
      previous.deliver(type: "closed", text: "You connected from somewhere else.")
      previous.close
    end
    player.client = client
    player.disconnected_at = nil
    @clients[client] = player
    @logger.info("player #{player} reconnected")
    welcome(player, token)
    look(player)
  end

  def refuse(client, code, text)
    client.deliver(type: "error", code: code, text: text)
  end

  def welcome(player, token)
    player.deliver(type: "welcome", name: player.name, token: token)
  end

  def name_taken?(name)
    (@players.values + @configuration.npcs.values).any? { |c| c.name.casecmp?(name) }
  end

  def command(player, text)
    text = text.to_s.scrub("").gsub(/[[:cntrl:]]/, " ").strip[0, MAX_COMMAND_LENGTH]
    return if text.empty?
    text = "say #{text[1..]}" if text.start_with?("'")

    verb, argument = text.split(/\s+/, 2)
    verb = verb.downcase
    verb = ALIASES.fetch(verb, verb)
    if COMMANDS.include?(verb)
      send(verb, player, argument.to_s)
    elsif (destination = find_exit(player, text))
      move_player(player, destination)
    else
      tell("You don't know how to do that. Type help to see what you can do.", player)
    end
  end

  # Commands

  def look(player, argument = "")
    query = argument.sub(/\Aat\s+/i, "")
    return describe_location(player) if query.empty?

    things = player.location.items + player.inventory + characters_in(player.location)
    thing = find(things, query)
    if thing
      tell(thing.description.to_s.empty? ? "You see nothing special." : thing.description, player)
    else
      tell("You don't see that here.", player)
    end
  end

  def go(player, argument)
    query = argument.sub(/\Ato\s+/i, "")
    return tell("Go where?", player) if query.empty?
    destination = find_exit(player, query)
    return tell("You can't go there from here.", player) if destination.nil?
    move_player(player, destination)
  end

  def get(player, argument)
    return tell("Get what?", player) if argument.empty?
    item = find(player.location.items, argument)
    return tell("You don't see that here.", player) if item.nil?
    transfer(item, player.location.items, player.inventory)
    tell("You pick up: #{item}.", player)
    announce("#{player} picks up: #{item}.", player.location, except: player)
  end

  def drop(player, argument)
    return tell("Drop what?", player) if argument.empty?
    item = find(player.inventory, argument)
    return tell("You aren't carrying that.", player) if item.nil?
    transfer(item, player.inventory, player.location.items)
    tell("You drop: #{item}.", player)
    announce("#{player} drops: #{item}.", player.location, except: player)
  end

  def inventory(player, _argument)
    return tell("You aren't carrying anything.", player) if player.inventory.empty?
    tell("You are carrying: #{player.inventory.join(", ")}.", player)
  end

  def say(player, argument)
    return tell("Say what?", player) if argument.strip.empty?
    tell("You say: #{argument.strip}", player, style: "speech")
    announce("#{player} says: #{argument.strip}", player.location, except: player, style: "speech")
  end

  def who(player, _argument)
    tell("Playing now: #{@players.values.map(&:name).sort.join(", ")}.", player)
  end

  def help(player, _argument)
    tell(HELP, player, style: "help")
  end

  def quit(player, _argument)
    client = player.client
    remove(player, "#{player} leaves.")
    client.deliver(type: "closed", text: "Goodbye, #{player}.")
    client.close
  end

  # The world

  def move_player(player, destination)
    move(player, destination)
    describe_location(player)
  end

  def move(character, destination)
    announce("#{character} leaves for: #{destination}.", character.location, except: character)
    character.location = destination
    announce("#{character} arrives.", destination, except: character)
  end

  def roam(npc, now)
    if npc.next_move_at && now >= npc.next_move_at
      destination = @configuration.find_location(npc.location.destinations.sample(random: @random))
      move(npc, destination) if destination
      npc.next_move_at = nil
    end
    npc.next_move_at ||= now + @random.rand(ROAM_SECONDS)
  end

  # Takes a player out of the world, leaving their belongings behind.
  def remove(player, text)
    player.location.items.concat(player.inventory)
    player.inventory.clear
    @players.delete(player.id)
    @clients.delete(player.client)
    announce(text, player.location, except: player)
    @logger.info("player #{player} left")
  end

  def describe_location(player)
    location = player.location
    player.deliver(
      type: "room",
      name: location.name,
      description: location.description,
      exits: exits(location).map { |l| { id: l.id, name: l.name } },
      items: location.items.map(&:name),
      characters: (characters_in(location) - [player]).map(&:name),
    )
  end

  def exits(location)
    location.destinations.map { |id| @configuration.find_location(id) }
  end

  def characters_in(location)
    (@configuration.npcs.values + @players.values).select { |c| c.location.equal?(location) }
  end

  def find_exit(player, query)
    exits(player.location).find { |l| l.id == query } || find(exits(player.location), query)
  end

  # Finds something by its full name, or by the start of any words in it:
  # "sword" and "rusty sw" both match "Rusty old sword".
  def find(things, query)
    wanted = words(query)
    return if wanted.empty?
    things.find { |t| words(t.name) == wanted } ||
      things.find { |t| wanted.all? { |w| words(t.name).any? { |n| n.start_with?(w) } } }
  end

  def words(text)
    text.downcase.scan(/[\p{L}\p{N}]+/) - ["the"]
  end

  # Moves this very item: Array#delete would also remove equal ones.
  def transfer(item, from, to)
    from.delete_at(from.index { |i| i.equal?(item) })
    to.push(item)
  end

  def tell(text, player, style: "normal")
    player.deliver(type: "message", style: style, text: text)
  end

  def announce(text, location, except:, style: "event")
    @players.each_value do |player|
      tell(text, player, style: style) if player.location.equal?(location) && !player.equal?(except)
    end
  end
end
