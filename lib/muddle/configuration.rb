require "yaml"
require "logger"
require_relative "location/location"
require_relative "item/weapon"
require_relative "character/non_player_character"
require_relative "error/error"

class Configuration
  attr_reader :locations, :items, :npcs, :start_location
  # Whether players can attack each other.
  attr_reader :pvp
  # How likely players are to lose something they carry when defeated, from 0 to 1.
  attr_reader :item_loss_chance

  def initialize(logger: Logger.new($stdout))
    @locations = {}
    @items = {}
    @npcs = {}
    @pvp = false
    @item_loss_chance = 0.1
    @logger = logger
  end

  def parse_dict(config)
    parse_settings(config)
    parse_items(config["items"])
    parse_locations(config["locations"])
    parse_start(config["start"])
    parse_npcs(config["npcs"])
  end

  def parse(filename)
    parse_dict(YAML.load_file(filename))
  end

  def find_location(id)
    @locations[id]
  end

  private

  def parse_settings(config)
    @pvp = config.fetch("pvp", @pvp)
    raise "pvp must be true or false" unless [true, false].include?(@pvp)
    @item_loss_chance = config.fetch("item_loss_chance", @item_loss_chance)
    unless @item_loss_chance.is_a?(Numeric) && @item_loss_chance.between?(0, 1)
      raise "item_loss_chance must be a number from 0 to 1"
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
      when "weapon"
        damage = whole_number(item.fetch("damage", 0), 0, "damage of item #{id}")
        i = Weapon.new(id, name, description, damage)
      else
        raise "unknown item type #{item["type"]}"
      end
      i.respawn = item["respawn"]
      unless i.respawn.nil? || (i.respawn.is_a?(Numeric) && i.respawn.positive?)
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
        to = location["to"]
      else
        to = []
      end
      items = []
      if location.key?("items")
        target_items = location["items"]
        target_items.each do |target_item|
          if @items.key?(target_item)
            item = @items[target_item].clone
            item.key = "#{id}/#{target_item}/#{items.count { |i| i.id == target_item } + 1}"
            items.push(item)
          else
            raise UnknownItemError.new("unknown item #{target_item} in location #{id}")
          end
        end
      end
      l = Location.new(id, name, description, to, items)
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
      if npc["location"].nil?
        raise "missing npc location"
      end
      location = find_location(npc["location"])
      if location.nil?
        raise UnknownLocationError.new("unknown npc location #{npc["location"]}")
      end
      n = NonPlayerCharacter.new(id, name, description, hitpoints, location, damage: damage, respawn: respawn)
      @logger.info("configured npc: #{n}")
      @npcs[id] = n
    end
    @logger.info("configured #{@npcs.length} npc(s)")
  end
end
