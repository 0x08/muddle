require "logger"
require "securerandom"
require_relative "character/player"
require_relative "adventure"
require_relative "combat"

# The game itself. It knows nothing about accounts (see Lobby) or networking: a
# "client" is any object with deliver(event), where an event is a hash with a
# :type.
#
# The engine isn't thread safe. Everything must be called from one place, one
# call at a time (see MuddleServer#run_game_loop).
class MuddleEngine
  include Adventure
  include Combat

  MAX_COMMAND_LENGTH = 500
  # How long a disconnected player stays in the world, waiting to reconnect.
  LINGER_SECONDS = 60
  MAX_CARRIED = 15
  # When copies of items without a respawn time disappear, if left behind.
  LEFTOVER_SECONDS = 300
  HOMEWARD_SECONDS = 8
  # Reports that are kept until the administrator closes them, and how many
  # each player can send in an hour.
  MAX_BUGS = 1000
  BUGS_PER_HOUR = 5

  # The place where an item reappears, with the item to copy.
  Home = Struct.new(:item, :location, :refill_at) do
    def empty? = location.items.none? { |i| i.key == item.key }
  end

  HELP = <<~TEXT.freeze
    look (l): look around
    look <something>: take a closer look at something or someone
    go <place>: go somewhere; the place or its direction (n, north) alone works too
    get <item>: pick something up
    drop <item>: put something down
    inventory (i): see what you are carrying
    use <item>: do something with it
    eat <item>, drink <item>: regain health
    give <item> to <someone>: hand it over
    journal (j): read what you have found out
    attack <someone>: start a fight; walk away to end it
    health: see how you are doing
    score: see what the treasures you have found are worth
    talk <someone>: hear what they have to say; most know more than one thing
    say <text> (or '...): talk to everyone here
    story: read how it all began
    who: see who is playing
    bug <text>: tell the people behind this game what went wrong, or could be better
    quit (switch): go back to your characters, to play another one, go to another world or log out; you keep what you carry
  TEXT

  ALIASES = {
    "l" => "look", "examine" => "look", "x" => "look", "i" => "inventory",
    "inv" => "inventory", "take" => "get", "walk" => "go", "kill" => "attack", "hit" => "attack", "hp" => "health",
    "drink" => "eat", "j" => "journal", "?" => "help", "h" => "help", "switch" => "quit",
    "search" => "look", "ask" => "talk", "speak" => "talk", "hi" => "hello", "hey" => "hello", "greet" => "hello",
  }.freeze

  COMMANDS = %w[look go get drop inventory attack health talk hello give use eat journal score story say who bug help quit].freeze

  def initialize(configuration, max_players: 100, logger: Logger.new($stdout), random: Random.new, clock: Time)
    @configuration = configuration
    @max_players = max_players
    @logger = logger
    @random = random
    @clock = clock
    @bugs = [] # the lobby lets all worlds share a list
    @homes = configuration.locations.each_value.flat_map do |location|
      location.items.select(&:respawn).map { |item| Home.new(item.clone, location) }
    end
    @players = {} # id => Player, for everyone who is in the world
  end

  # What players reported with the command "bug", as hashes that can be saved.
  attr_accessor :bugs

  def id = @configuration.id
  def name = @configuration.name
  def summary = @configuration.summary

  def online
    @players.each_value.count(&:client)
  end

  # For players who never come back: others can use their unique items again.
  def forget(player)
    leave(player)
    player.inventory.each { |item| return_home(item) }
    player.inventory.clear
  end

  # Brings a player into the world, or back in touch with it.
  def enter(player, client)
    player.client = client
    player.disconnected_at = nil
    lost = player.newcomer || (!present?(player) && getting_started?(player))
    unless present?(player)
      @players[player.id] = player
      @logger.info("player #{player} entered")
      tell("Welcome#{" to #{name}" if name != id}, #{player}. Type help to see what you can do.", player, style: "system")
      announce("#{player} appears.", player.location, except: player)
    end
    if player.newcomer
      player.newcomer = false
      story(player) if @configuration.story
    end
    look(player)
    tell(@configuration.hint, player, style: "hint") if lost && @configuration.hint
  end

  def leave(player)
    remove(player, "#{player} fades away.") if present?(player)
  end

  # The player stays in the world for a while, waiting to reconnect.
  def disconnect(player, now)
    player.client = nil
    player.disconnected_at = now
  end

  def renamed(player, old_name)
    announce("#{old_name} is now called #{player}.", player.location, except: player) if present?(player)
  end

  def present?(player)
    !player.nil? && @players.key?(player.id)
  end

  # How many notes are in a player's journal, and how many there are to find.
  def journal_progress(player)
    [player.notes.count { |key| @configuration.notes.key?(key) }, @configuration.notes.size]
  end

  def full?
    @players.size >= @max_players
  end

  def npc_named?(name)
    @configuration.npcs.each_value.any? { |npc| npc.name.casecmp?(name) }
  end

  def start_location
    @configuration.start_location
  end

  def find_location(id)
    @configuration.find_location(id)
  end

  # Move the world forward; called regularly by the game loop.
  def tick(now)
    @configuration.npcs.each_value do |npc|
      bring_back(npc, now)
      roam(npc, now)
    end
    fight(now)
    everyone.each { |character| heal(character, now) }
    @homes.each { |home| refill(home, now) }
    @configuration.locations.each_value { |location| clear_away(location, now) }
    @players.values.each do |player|
      next if player.client || now - player.disconnected_at < LINGER_SECONDS
      leave(player)
    end
  end

  def command(player, text)
    text = text.to_s.scrub("").gsub(/[[:cntrl:]]/, " ").strip[0, MAX_COMMAND_LENGTH]
    return if text.empty?
    text = "say #{text[1..]}" if text.start_with?("'")

    return if use_phrase(player, text)
    verb, argument = text.split(/\s+/, 2)
    verb = verb.downcase
    verb = ALIASES.fetch(verb, verb)
    if COMMANDS.include?(verb)
      send(verb, player, argument.to_s)
    elsif (way = find_exit(player, text))
      travel(player, way)
    elsif Location.direction(text)
      tell("You can't go there from here.", player)
    else
      tell("You don't know how to do that. Try look, talk, get, use or go, or type help to see everything you can do.", player)
    end
  end

  # The world without its players, as plain hashes and strings. Items that
  # somebody carries aren't included.
  def state
    items = @configuration.locations.each_value.flat_map do |location|
      location.items.map { |item| [item.key, item_state(item, "location" => location.id)] }
    end
    { "npcs" => @configuration.npcs.transform_values { |npc| npc.location&.id }.compact, "items" => items.to_h }
  end

  def item_state(item, place)
    item.copy ? place.merge("copy_of" => item.id) : place
  end

  # Puts a freshly configured world back in a saved state. The configuration
  # may have changed since: whatever no longer exists is skipped, and anything
  # new is left where the configuration puts it.
  def restore(state, characters)
    check_same_world(state["npcs"] || {})
    (state["npcs"] || {}).each do |id, location_id|
      npc = @configuration.npcs[id]
      location = find_location(location_id)
      npc.location = location if npc && location && npc.goes_to?(location)
    end
    restore_items(state["items"] || {}, characters)
  end

  # Whether any of these NPCs, by id, live in this world.
  def knows_any?(npcs)
    npcs.keys.any? { |id| @configuration.npcs.key?(id) }
  end

  # Puts back a player who was in the world when it was saved.
  def put_back(player, now)
    @players[player.id] = player
    disconnect(player, now)
  end

  private

  # The first note may come by itself, from the place where everyone starts.
  def getting_started?(player)
    found, total = journal_progress(player)
    total > 1 && found <= 1
  end

  # In another world, most of what players carry doesn't exist.
  def check_same_world(npcs)
    return if npcs.empty? || knows_any?(npcs)
    raise "The saved world belongs to another world file: this one has none of its NPCs (#{npcs.keys.first(3).join(", ")}...)"
  end

  def restore_items(saved, characters)
    homes = @configuration.locations.values.flat_map { |l| l.items.map { |item| [item.key, [item, l]] } }.to_h
    saved.each do |key, place|
      item, home = homes[key]
      target = characters[place["character"]]&.inventory || find_location(place["location"])&.items
      next if target.nil?
      if item
        transfer(item, home.items, target)
        detach(item) unless target.equal?(home.items)
      elsif (original = @configuration.items[place["copy_of"]])
        copy = original.clone
        copy.key = key
        copy.copy = true
        target.push(copy)
      end
    end
  end

  # An item that reappears becomes a copy with its own key once it's taken, so
  # that its key is free for the next one.
  def detach(item)
    item.expires_at = nil
    make_copy(item, item.key) if item.respawn && !item.copy
  end

  def make_copy(item, source)
    item.copy = true
    item.key = "#{source}/#{SecureRandom.hex(8)}"
    item
  end

  def refill(home, now)
    return home.refill_at = nil unless home.empty?
    home.refill_at ||= now + home.item.respawn
    return if now < home.refill_at
    home.refill_at = nil
    home.location.items.push(home.item.clone)
    announce("Something catches your eye: #{home.item}.", home.location)
  end

  # Copies that nobody picks up disappear, or the world would fill up with them.
  def clear_away(location, now)
    location.items.select(&:copy).each do |item|
      item.expires_at ||= now + (item.respawn || LEFTOVER_SECONDS)
      next if now < item.expires_at
      location.items.delete_if { |i| i.equal?(item) }
      announce("#{item} is gone.", location)
    end
  end

  # Commands

  def look(player, argument = "")
    query = argument.sub(/\Aat\s+/i, "")
    return describe_location(player) if query.empty?

    things = player.inventory
    things += player.location.items + characters_in(player.location) if lit?(player.location)
    thing = find(things, query)
    if thing
      description = thing.is_a?(Reactive) ? thing.description_for(player) : thing.description
      description = "You see nothing special." if description.to_s.empty?
      extra = thing.is_a?(Character) ? condition(thing) : thing.details
      description += " #{extra}" if extra
      tell(description, player)
    elsif !too_dark?(player)
      tell("You don't see that here.", player)
    end
  end

  def go(player, argument)
    query = argument.sub(/\Ato\s+/i, "")
    return tell("Go where?", player) if query.empty?
    way = find_exit(player, query)
    return tell("You can't go there from here.", player) if way.nil?
    travel(player, way)
  end

  def get(player, argument)
    return tell("Get what?", player) if argument.empty?
    return if too_dark?(player)
    item = find(player.location.items, argument)
    return tell("You don't see that here.", player) if item.nil?
    return tell("You can't carry any more.", player) if player.inventory.size >= MAX_CARRIED
    return tell("You have enough of those: #{item}.", player) if enough?(player, item)
    transfer(item, player.location.items, player.inventory)
    detach(item)
    tell("You pick up: #{item}.", player)
    add_note(player, "item/#{item.id}")
    announce("#{player} picks up: #{item}.", player.location, except: player)
  end

  # Or people would stock up on things that reappear.
  def enough?(player, item)
    item.limit && player.inventory.count { |i| i.id == item.id } >= item.limit
  end

  def drop(player, argument)
    return tell("Drop what?", player) if argument.empty?
    item = find(player.inventory, argument)
    return tell("You aren't carrying that.", player) if item.nil?
    return if store_treasure(player, item)
    transfer(item, player.inventory, player.location.items)
    tell("You drop: #{item}.", player)
    announce("#{player} drops: #{item}.", player.location, except: player)
  end

  def inventory(player, _argument)
    return tell("You aren't carrying anything.", player) if player.inventory.empty?
    lines = player.inventory.map do |item|
      item.equal?(player.weapon) || item.equal?(player.armor) ? "#{item} (in use)" : item.to_s
    end
    tell(["You are carrying:", *lines].join("\n• "), player)
  end

  def say(player, argument)
    return tell("Say what?", player) if argument.strip.empty?
    tell("You say: #{argument.strip}", player, style: "speech")
    announce("#{player} says: #{argument.strip}", player.location, except: player, style: "speech")
  end

  def talk(player, argument)
    return if too_dark?(player)
    query = argument.sub(/\A(to|with)(\s+|\z)/i, "")
    subject = /(\A|\s+)about\b.*/i # people decide for themselves what they talk about
    others = characters_in(player.location) - [player]
    character = find(others, query) || find(others, query.sub(subject, ""))
    if character.nil? && query.sub(subject, "").empty?
      npcs = others.grep_v(Player)
      return tell("There is nobody here to talk to.", player) if npcs.empty?
      return tell("Talk to who? Here you can talk to: #{npcs.map(&:name).join(", ")}.", player) if npcs.size > 1
      character = npcs.first
    end
    if character.nil?
      tell("You don't see them here.", player)
    elsif character.is_a?(Player)
      tell("Just say something. #{character} can hear you.", player)
    elsif fighting?(character)
      tell("#{character} is in no mood to talk.", player)
    elsif (lines = character.lines_for(player)).empty?
      tell("#{character} doesn't answer.", player)
    else
      announce("#{player} talks to #{character}.", player.location, except: player)
      line = lines[player.heard[[character.id, lines]] % lines.size]
      player.heard[[character.id, lines]] += 1
      tell("#{character} says: #{line}", player, style: "speech")
      add_note(player, "npc/#{character.id}")
    end
  end

  def story(player, _argument = "")
    tell(@configuration.story || "Nobody remembers how it all began.", player)
  end

  # Greeting an NPC starts a conversation; players just hear it.
  def hello(player, argument)
    others = lit?(player.location) ? characters_in(player.location) - [player] : []
    npcs = others.grep_v(Player)
    if argument.empty? ? npcs.any? && npcs == others : find(npcs, argument)
      talk(player, argument)
    else
      say(player, "Hello #{argument}")
    end
  end

  def bug(player, argument)
    text = argument.strip
    return tell("What's wrong, or what could be better? Type it behind the word bug.", player) if text.empty?
    now = @clock.now.to_i
    if @bugs.size >= MAX_BUGS || @bugs.count { |b| b["player"] == player.id && now - b["time"] < 3600 } >= BUGS_PER_HOUR
      return tell("That's a lot of reports. Try again later.", player)
    end
    number = (@bugs.map { |b| b["number"] }.max || 0) + 1
    @bugs << { "number" => number, "time" => now, "player" => player.id, "character" => player.name, "world" => id,
               "location" => player.location.id, "text" => text }
    @logger.info("bug #{number} reported by #{player}")
    tell("Thank you! Your report has been saved.", player, style: "system")
  end

  def who(player, _argument)
    tell("Playing now: #{@players.values.map { |p| p.title ? "#{p} (#{p.title})" : p.name }.sort.join(", ")}.", player)
  end

  def help(player, _argument)
    tell(treasures.any? ? HELP : HELP.lines.grep_v(/^score:/).join, player, style: "help")
  end

  def quit(player, _argument)
    remove(player, "#{player} leaves.")
  end

  # The world

  def travel(player, way)
    destination = find_location(way.destination)
    unless can_open?(player, way)
      return tell("The way to #{destination} is closed. You don't have what it takes to open it.", player)
    end
    tell("You open the way with: #{key_for(player, way)}.", player) if way.keys
    player.came_from = player.location.id
    move(player, destination)
    arrive(player)
  end

  def move(character, destination)
    announce("#{character} leaves for: #{destination}.", character.location, except: character)
    character.location = destination
    character.target = nil
    announce("#{character} arrives.", destination, except: character)
  end

  def roam(npc, now)
    return if npc.location.nil? || fighting?(npc)
    return go_home(npc, now) unless npc.goes_to?(npc.location)
    if npc.next_move_at && now >= npc.next_move_at
      destinations = npc.location.open_destinations.map { |id| find_location(id) }
      destination = destinations.select { |location| npc.goes_to?(location) }.sample(random: @random)
      move(npc, destination) if destination
      npc.next_move_at = nil
    end
    npc.next_move_at ||= now + @random.rand(@configuration.roam_seconds)
  end

  # Step by step, for characters that followed somebody out of their territory.
  def go_home(npc, now)
    npc.next_move_at = now + HOMEWARD_SECONDS if npc.next_move_at.nil? || npc.next_move_at > now + HOMEWARD_SECONDS
    return if now < npc.next_move_at
    npc.next_move_at = nil
    move(npc, next_step(npc.location, npc.home) || npc.home)
  end

  # The first step on the shortest way that needs no keys, or nil.
  def next_step(from, to)
    first_steps = { from.id => nil }
    queue = [from]
    while (location = queue.shift)
      return first_steps[location.id] if location.equal?(to)
      location.open_destinations.each do |id|
        next if first_steps.key?(id)
        destination = find_location(id)
        first_steps[id] = first_steps[location.id] || destination
        queue << destination
      end
    end
  end

  # Takes a player out of the world, along with their belongings.
  def remove(player, text)
    @players.delete(player.id)
    player.client = nil
    player.target = nil
    announce(text, player.location, except: player)
    @logger.info("player #{player} left")
  end

  def describe_location(player)
    location = player.location
    return describe_darkness(player) unless lit?(location)
    player.deliver(
      type: "room",
      name: location.name,
      description: location.description_for(player),
      safe: location.safe?,
      exits: describe_exits(player, location.exits_for(player)),
      items: location.items.map(&:name),
      characters: (characters_in(location) - [player]).map(&:name),
    )
    add_note(player, "location/#{location.id}")
  end

  def characters_in(location)
    (@configuration.npcs.values + @players.values).select { |c| c.location.equal?(location) }
  end

  # Finds the way to go by id, direction or name.
  def find_exit(player, query)
    exits = player.location.exits_for(player)
    direction = Location.direction(query)
    found = exits.find { |e| e.destination == query } || (direction && exits.find { |e| e.direction == direction })
    return found if found
    # "north" shouldn't lead east just because the North beach is there.
    exits = exits.reject(&:direction) if direction
    location = find(exits.map { |e| find_location(e.destination) }, query)
    exits.find { |e| e.destination == location&.id }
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

  def tell(text, character, style: "normal")
    character.deliver(type: "message", style: style, text: text)
  end

  def announce(text, location, except: nil, style: "event")
    except = Array(except)
    @players.each_value do |player|
      next if !player.location.equal?(location) || except.include?(player)
      # In the dark, people only hear what's said.
      next if style == "event" && !lit?(location)
      tell(text, player, style: style)
    end
  end
end
