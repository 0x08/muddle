require "yaml"
require "logger"
require_relative "location/location"
require_relative "effect"
require_relative "item/armor"
require_relative "item/food"
require_relative "item/light"
require_relative "item/weapon"
require_relative "character/non_player_character"
require_relative "error/error"

class Configuration
  # What tells this world apart from others in the saved state. By default it
  # comes from the name of the file.
  attr_reader :id
  # What players see when they choose a world. The summary can be nil.
  attr_reader :name, :summary
  attr_reader :locations, :items, :npcs, :start_location
  # Whether players can attack each other.
  attr_reader :pvp
  # How likely players are to lose something they carry when defeated, from 0 to 1.
  attr_reader :item_loss_chance
  # Told to new characters; nil if there's none.
  attr_reader :story
  # Told to whoever has yet to get going; nil if there's none.
  attr_reader :hint
  # What players write in their journal, by the key of what it's about.
  attr_reader :notes
  # How long it takes to regain one hitpoint, and how long NPCs stay somewhere.
  attr_reader :heal_seconds, :roam_seconds

  def initialize(logger: Logger.new($stdout))
    @id = "world"
    @locations = {}
    @items = {}
    @npcs = {}
    @notes = {}
    @pvp = false
    @item_loss_chance = 0.1
    @heal_seconds = 10
    @roam_seconds = 20.0..60.0
    @logger = logger
  end

  def parse_dict(config)
    parse_names(config)
    parse_settings(config)
    parse_items(config["items"])
    parse_locations(config["locations"])
    parse_start(config["start"])
    parse_npcs(config["npcs"])
    check_reactions
  end

  def parse(filename)
    @id = File.basename(filename, ".*")
    @id = File.basename(File.dirname(File.expand_path(filename))) if @id == "world"
    config = YAML.load_file(filename)
    raise "#{filename} isn't a world" unless config.is_a?(Hash)
    parse_dict(config)
  end

  def find_location(id)
    @locations[id]
  end

  private

  def parse_names(config)
    @id = config.fetch("id", @id)
    raise "id must be a word of letters, digits, - or _" unless @id.is_a?(String) && @id.match?(/\A[\w-]+\z/)
    @name = config.fetch("name", @id)
    @summary = config["summary"]
    raise "name must be text" unless @name.is_a?(String) && !@name.strip.empty?
    raise "summary must be text" unless @summary.nil? || @summary.is_a?(String)
  end

  def parse_settings(config)
    @pvp = config.fetch("pvp", @pvp)
    raise "pvp must be true or false" unless [true, false].include?(@pvp)
    @item_loss_chance = chance(config.fetch("item_loss_chance", @item_loss_chance), "item_loss_chance")
    @story = config["story"]
    raise "story must be text" unless @story.nil? || @story.is_a?(String)
    @hint = config["hint"]
    raise "hint must be text" unless @hint.nil? || @hint.is_a?(String)
    @heal_seconds = config.fetch("heal_seconds", @heal_seconds)
    raise "heal_seconds must be a number above 0" unless seconds?(@heal_seconds)
    parse_roam_seconds(config["roam_seconds"]) if config.key?("roam_seconds")
  end

  def parse_roam_seconds(range)
    unless range.is_a?(Array) && range.size == 2 && range.all? { |s| seconds?(s) } && range.first <= range.last
      raise "roam_seconds must be the shortest and longest time, like [20, 60]"
    end
    @roam_seconds = range.first.to_f..range.last.to_f
  end

  def seconds?(value)
    value.is_a?(Numeric) && value.positive?
  end

  def chance(value, description)
    return value if value.is_a?(Numeric) && value.between?(0, 1)
    raise "#{description} must be a number from 0 to 1"
  end

  # Exits are given as { direction => location }, or as a list of locations if
  # they have no particular direction.
  def parse_exits(id, to)
    return to.map { |destination| Location::Exit.new(destination) } unless to.is_a?(Hash)
    to.map do |text, destination|
      direction = Location.direction(text.to_s)
      raise "unknown direction #{text} in location #{id}" if direction.nil?
      Location::Exit.new(destination, direction)
    end
  end

  # Exits are locked by { direction or location => item }.
  def lock_exits(id, exits, locked)
    locked.each do |where, item|
      direction = Location.direction(where.to_s)
      ways = exits.select { |e| e.destination == where || (direction && e.direction == direction) }
      raise "location #{id} has no exit #{where} to lock" if ways.empty?
      raise UnknownItemError.new("unknown item #{item} opens #{where} of location #{id}") unless @items.key?(item)
      ways.each { |way| way.key = item }
    end
  end

  # What giving or using items does, see Effect.
  def parse_effects(key, effects, text, takes:)
    effects.to_h do |item, effect|
      raise UnknownItemError.new("unknown item #{item} in #{key}") unless @items.key?(item)
      raise "#{key} needs #{text} for item #{item}" unless effect.is_a?(Hash) && effect[text].is_a?(String)
      gives = effect.fetch("gives", []).map do |gift|
        @items[gift] or raise UnknownItemError.new("unknown item #{gift} given by #{key}")
      end
      phrases = effect.fetch("phrases", [])
      unless phrases.is_a?(Array) && phrases.all? { |phrase| phrase.is_a?(String) && !phrase.strip.empty? }
        raise "phrases of item #{item} in #{key} must be a list of texts"
      end
      add_note("#{key}/#{item}", effect)
      [item, Effect.new(text: effect[text], gives: gives, takes: effect.fetch("takes", takes), once: effect["once"],
                        title: effect["title"], phrases: phrases.map { |phrase| Effect.plain(phrase) }, announces: effect["announces"])]
    end
  end

  def add_note(key, config)
    note = config["note"] or return
    raise "note of #{key} must be text" unless note.is_a?(String)
    @notes[key] = note
  end

  def flag(config, name, description)
    value = config.fetch(name, false)
    raise "#{name} of #{description} must be true or false" unless [true, false].include?(value)
    value
  end

  def texts?(value)
    value.is_a?(Array) && value.all?(String)
  end

  def parse_descriptions(description, config)
    after = config.fetch("description_after", {})
    unless after.is_a?(Hash) && texts?(after.values)
      raise "description_after of #{description} must have a text for everything"
    end
    after
  end

  # Can only be done when everything has been parsed.
  def check_reactions
    known = @locations.flat_map { |id, location| location.uses.keys.map { |item| "location/#{id}/#{item}" } }
    known += @npcs.flat_map { |id, npc| npc.wants.keys.map { |item| "npc/#{id}/#{item}" } }
    reactions = @locations.to_h { |id, location| ["location #{id}", location.description_after.keys] }
    reactions.merge!(@npcs.to_h { |id, npc| ["npc #{id}", npc.says_after.keys + npc.description_after.keys] })
    reactions.each do |name, keys|
      unknown = keys - known
      raise "#{name} reacts to unknown #{unknown.join(", ")}" if unknown.any?
    end
  end

  # Not necessarily wrong, but probably a mistake.
  def check_way_back(location)
    location.exits.each do |way|
      back = @locations[way.destination].exits.find { |e| e.destination == location.id && e.direction }
      next if way.direction.nil? || back.nil? || back.direction == Location::OPPOSITES[way.direction]
      @logger.warn("#{way.destination} is #{way.direction} of #{location.id}, but the way back is #{back.direction}")
    end
  end

  def parse_roams(id, roams)
    return roams if [true, false].include?(roams)
    raise "roams of npc #{id} must be true, false or a list of locations" unless roams.is_a?(Array)
    unknown = roams.reject { |location| @locations.key?(location) }
    raise UnknownLocationError.new("npc #{id} roams in unknown location #{unknown.first}") if unknown.any?
    roams
  end

  def parse_drops(id, drops)
    drops.to_h do |item, value|
      raise UnknownItemError.new("unknown item #{item} dropped by npc #{id}") unless @items.key?(item)
      [@items[item], chance(value, "chance of npc #{id} dropping #{item}")]
    end
  end

  def whole_number(value, minimum, description)
    return value if value.is_a?(Integer) && value >= minimum
    raise "#{description} must be a whole number of at least #{minimum}"
  end

  def parse_items(items)
    if items.nil? or items.length == 0
      raise MissingItemsError.new("items cannot be empty")
    end
    items.each do |id, item|
      name = item["name"]
      description = item["description"]
      case item["type"]
      when nil
        i = Item.new(id, name, description)
      when "armor"
        i = Armor.new(id, name, description, whole_number(item["protection"], 1, "protection of item #{id}"))
      when "food"
        i = Food.new(id, name, description, whole_number(item["heals"], 1, "heals of item #{id}"))
      when "light"
        i = Light.new(id, name, description)
      when "weapon"
        damage = whole_number(item.fetch("damage", 0), 0, "damage of item #{id}")
        i = Weapon.new(id, name, description, damage)
      else
        raise "unknown item type #{item["type"]}"
      end
      add_note("item/#{id}", item)
      i.respawn = item["respawn"]
      unless i.respawn.nil? || seconds?(i.respawn)
        raise "respawn of item #{id} must be a number of seconds"
      end
      @logger.info("configured item: #{i}")
      @items[id] = i
    end
    @logger.info("configured #{@items.length} item(s)")
  end

  def parse_locations(locations)
    if locations.nil? or locations.length == 0
      raise MissingLocationsError.new("locations cannot be empty")
    end
    locations.each do |id, location|
      name = location["name"]
      description = location["description"]
      if location.key?("to")
        to = parse_exits(id, location["to"])
      else
        to = []
      end
      lock_exits(id, to, location.fetch("locked", {}))
      add_note("location/#{id}", location)
      safe = flag(location, "safe", "location #{id}")
      dark = flag(location, "dark", "location #{id}")
      uses = parse_effects("location/#{id}", location.fetch("uses", {}), "text", takes: false)
      items = []
      if location.key?("items")
        target_items = location["items"]
        target_items.each do |target_item|
          if @items.key?(target_item)
            item = @items[target_item].clone
            item.key = "#{id}/#{target_item}/#{items.count { |i| i.id == target_item } + 1}"
            item.home = id
            items.push(item)
          else
            raise UnknownItemError.new("unknown item #{target_item} in location #{id}")
          end
        end
      end
      l = Location.new(id, name, description, to, items, safe: safe, dark: dark, uses: uses,
                                                         description_after: parse_descriptions("location #{id}", location))
      @logger.info("configured location: #{l}")
      @locations[id] = l
    end
    @locations.each do |_, location|
      location.destinations.each do |destination|
        unless @locations.key?(destination)
          raise UnknownLocationError.new("unknown destination #{destination}")
        end
      end
    end
    @locations.each_value { |location| check_way_back(location) }
    @logger.info("configured #{@locations.length} location(s)")
  end

  # New players appear here; defaults to the first location in the file.
  def parse_start(start)
    @start_location = start.nil? ? @locations.values.first : find_location(start)
    if @start_location.nil?
      raise UnknownLocationError.new("unknown start location #{start}")
    end
  end

  def parse_npcs(npcs)
    if npcs.nil? or npcs.length == 0
      raise MissingNpcsError.new("npcs cannot be empty")
    end
    npcs.each do |id, npc|
      name = npc["name"]
      description = npc["description"]
      hitpoints = whole_number(npc["hitpoints"], 1, "hitpoints of npc #{id}")
      damage = whole_number(npc.fetch("damage", 0), 0, "damage of npc #{id}")
      respawn = whole_number(npc.fetch("respawn", 120), 1, "respawn of npc #{id}")
      drops = parse_drops(id, npc.fetch("drops", {}))
      roams = parse_roams(id, npc.fetch("roams", true))
      says = npc.fetch("says", [])
      raise "says of npc #{id} must be a list of texts" unless texts?(says)
      says_after = npc.fetch("says_after", {})
      unless says_after.is_a?(Hash) && says_after.values.all? { |lines| texts?(lines) && lines.any? }
        raise "says_after of npc #{id} must have a list of texts for everything"
      end
      if npc["location"].nil?
        raise "missing npc location"
      end
      location = find_location(npc["location"])
      if location.nil?
        raise UnknownLocationError.new("unknown npc location #{npc["location"]}")
      end
      n = NonPlayerCharacter.new(id, name, description, hitpoints, location, damage: damage, respawn: respawn, drops: drops, roams: roams, says: says, says_after: says_after, description_after: parse_descriptions("npc #{id}", npc),
                                                                             wants: parse_effects("npc/#{id}", npc.fetch("wants", {}), "says", takes: true),
                                                                             aggressive: flag(npc, "aggressive", "npc #{id}"), follows: flag(npc, "follows", "npc #{id}"))
      add_note("npc/#{id}", npc)
      @logger.info("configured npc: #{n}")
      @npcs[id] = n
    end
    @logger.info("configured #{@npcs.length} npc(s)")
  end
end
