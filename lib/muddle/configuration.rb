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
    @check_ways_back = true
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
    @check_ways_back = config.fetch("check_ways_back", @check_ways_back)
    raise "check_ways_back must be true or false" unless [true, false].include?(@check_ways_back)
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

  # Exits that change after something: { key => { direction => location or nil } }.
  def parse_exits_after(id, after)
    unless after.is_a?(Hash) && after.values.all?(Hash)
      raise "to_after of location #{id} must have directions for everything"
    end
    after.transform_values { |to| parse_exits(id, to) }
  end

  # Exits are locked by { direction or location => item, or a list of items of
  # which one is enough }.
  def lock_exits(id, exits, locked)
    locked.each do |where, keys|
      direction = Location.direction(where.to_s)
      ways = exits.select { |e| e.destination == where || (direction && e.direction == direction) }
      raise "location #{id} has no exit #{where} to lock" if ways.empty?
      keys = Array(keys)
      raise "exit #{where} of location #{id} needs something that opens it" if keys.empty?
      keys.each do |item|
        raise UnknownItemError.new("unknown item #{item} opens #{where} of location #{id}") unless @items.key?(item)
      end
      ways.each { |way| way.keys = keys }
    end
  end

  # What giving or using items does, see Effect.
  def parse_effects(key, effects, text, takes:)
    effects.each_key do |item|
      raise UnknownItemError.new("unknown item #{item} in #{key}") unless @items.key?(item)
    end
    parse_named_effects(key, effects, text, takes: takes)
  end

  # The same for things that don't need an item. Those are known by a name.
  def parse_named_effects(key, effects, text, takes: false, silent: false)
    raise "#{key} must have settings for everything that can be done" unless effects.is_a?(Hash)
    effects.to_h do |item, effect|
      unless effect.is_a?(Hash) && (effect[text].is_a?(String) || (silent && effect[text].nil?))
        raise "#{key} needs #{text} for #{item}"
      end
      gives = effect.fetch("gives", []).map do |gift|
        @items[gift] or raise UnknownItemError.new("unknown item #{gift} given by #{key}")
      end
      phrases = effect.fetch("phrases", [])
      unless phrases.is_a?(Array) && phrases.all? { |phrase| phrase.is_a?(String) && !phrase.strip.empty? }
        raise "phrases of #{item} in #{key} must be a list of texts"
      end
      add_note("#{key}/#{item}", effect)
      [item, Effect.new(text: effect[text], gives: gives, takes: effect.fetch("takes", takes), once: effect["once"],
                        title: effect["title"], phrases: phrases.map { |phrase| Effect.plain(phrase) }, announces: effect["announces"],
                        **parse_consequences("#{key}/#{item}", effect), **parse_conditions("#{key}/#{item}", effect))]
    end
  end

  # Whether the location in "to" exists can only be checked later.
  def parse_consequences(key, effect)
    amounts = %w[heals damage].to_h do |name|
      [name.to_sym, effect[name] && whole_number(effect[name], 1, "#{name} of #{key}")]
    end
    { to: effect["to"], **amounts }
  end

  def parse_conditions(key, effect)
    otherwise = effect["otherwise"]
    raise "otherwise of #{key} must be text" unless otherwise.nil? || otherwise.is_a?(String)
    { needs: list(effect, "if", key), unless: list(effect, "unless", key), from: effect["from"] && list(effect, "from", key),
      score: effect["score"] && whole_number(effect["score"], 1, "score of #{key}"), otherwise: otherwise }
  end

  # One text, or a list of them.
  def list(config, name, description)
    values = Array(config.fetch(name, []))
    raise "#{name} of #{description} must be a list" unless texts?(values)
    values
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
    effects = @locations.values.flat_map(&:effects).to_h
    @npcs.each { |id, npc| npc.wants.each { |item, effect| effects["npc/#{id}/#{item}"] = effect } }
    known = effects.keys + @items.keys.map { |id| "item/#{id}" }
    known += @items.values.select { |item| item.value.positive? }.map { |item| "treasure/#{item.id}" }
    reactions = @locations.to_h { |id, location| ["location #{id}", location.description_after.keys + location.exits_after.keys] }
    reactions.merge!(@npcs.to_h { |id, npc| ["npc #{id}", npc.says_after.keys + npc.description_after.keys + npc.aggressive_unless] })
    reactions.merge!(effects.transform_values { |effect| effect.needs + effect.unless })
    reactions.each do |name, keys|
      unknown = keys - known
      raise "#{name} reacts to unknown #{unknown.join(", ")}" if unknown.any?
    end
    effects.each do |name, effect|
      unknown = [effect.to, *effect.from].compact.reject { |id| @locations.key?(id) }
      raise UnknownLocationError.new("unknown location #{unknown.first} in #{name}") if unknown.any?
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
      i.value = whole_number(item.fetch("value", 0), 0, "value of item #{id}")
      i.limit = item["limit"] && whole_number(item["limit"], 1, "limit of item #{id}")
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
      after = parse_exits_after(id, location.fetch("to_after", {}))
      lock_exits(id, to + after.values.flatten.select(&:destination), location.fetch("locked", {}))
      add_note("location/#{id}", location)
      safe = flag(location, "safe", "location #{id}")
      dark = flag(location, "dark", "location #{id}")
      uses = parse_effects("location/#{id}", location.fetch("uses", {}), "text", takes: false)
      actions = parse_named_effects("location/#{id}", location.fetch("actions", {}), "text")
      actions.each { |action, effect| effect.phrases << Effect.plain(action) if effect.phrases.empty? }
      enter = parse_named_effects("location/#{id}", location.fetch("enter", {}), "text", silent: true)
      names = uses.keys + actions.keys + enter.keys
      raise "#{names.tally.max_by(&:last).first} of location #{id} means different things" if names.uniq.size < names.size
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
      l = Location.new(id, name, description, to, items, safe: safe, dark: dark, uses: uses, actions: actions, enter: enter, exits_after: after,
                                                         treasury: flag(location, "treasury", "location #{id}"),
                                                         description_after: parse_descriptions("location #{id}", location))
      @logger.info("configured location: #{l}")
      @locations[id] = l
    end
    @locations.each do |_, location|
      (location.exits + location.exits_after.values.flatten).filter_map(&:destination).each do |destination|
        unless @locations.key?(destination)
          raise UnknownLocationError.new("unknown destination #{destination}")
        end
      end
    end
    @locations.each_value { |location| check_way_back(location) } if @check_ways_back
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
                                                                             aggressive: flag(npc, "aggressive", "npc #{id}"), aggressive_unless: list(npc, "aggressive_unless", "npc #{id}"), follows: flag(npc, "follows", "npc #{id}"))
      add_note("npc/#{id}", npc)
      @logger.info("configured npc: #{n}")
      @npcs[id] = n
    end
    @logger.info("configured #{@npcs.length} npc(s)")
  end
end
