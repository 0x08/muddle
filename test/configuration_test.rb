require "minitest/autorun"
require "stringio"

require_relative "../lib/muddle/configuration"
require_relative "../lib/muddle/error/error"

class ConfigurationTest < Minitest::Test
  def test_parse
    dictionary =
      {
        "locations" => {
          "beach" => {
            "name" => "The beach",
            "description" => "You are on a beach. There is an old, beached shipwreck here covered in barnacles.",
            "to" => ["north_beach"],
            "items" => ["rusty_sword"],
          },
          "north_beach" => {
            "name" => "North beach",
            "description" => "You are north of the beach landing.",
            "to" => ["beach"],
          },
        },
        "items" => {
          "rusty_sword" => {
            "name" => "Rusty old sword",
            "description" => "It looks like this sword has been lying in the sand for a long time. It's very rusty.",
            "type" => "weapon",
            "damage" => 1,
          },
        },
        "npcs" => {
          "drunken_sailor" => {
            "name" => "Drunken sailor",
            "description" => "This sailor has obviously had a little too much rum.",
            "hitpoints" => 10,
            "location" => "beach",
          },
        },
      }

    config = Configuration.new
    config.parse_dict(dictionary)

    assert config.locations != nil
    assert_equal 2, config.locations.size

    assert_equal "beach", config.locations["beach"].id
    assert_equal "The beach", config.locations["beach"].name
    assert_equal "You are on a beach. There is an old, beached shipwreck here covered in barnacles.", config.locations["beach"].description
    assert_equal ["north_beach"], config.locations["beach"].destinations

    assert_equal "north_beach", config.locations["north_beach"].id
    assert_equal "North beach", config.locations["north_beach"].name
    assert_equal "You are north of the beach landing.", config.locations["north_beach"].description
    assert_equal ["beach"], config.locations["north_beach"].destinations

    assert_equal ["rusty_sword"], config.locations["beach"].items.map(&:id)
    assert_equal "beach", config.start_location.id

    assert config.items != nil
    assert_equal 1, config.items.size

    assert_equal "rusty_sword", config.items["rusty_sword"].id
    assert_equal "Rusty old sword", config.items["rusty_sword"].name
    assert_equal "It looks like this sword has been lying in the sand for a long time. It's very rusty.", config.items["rusty_sword"].description
    assert_equal 1, config.items["rusty_sword"].damage

    assert config.npcs != nil
    assert_equal 1, config.npcs.size

    assert_equal "drunken_sailor", config.npcs["drunken_sailor"].id
    assert_equal "Drunken sailor", config.npcs["drunken_sailor"].name
    assert_equal "This sailor has obviously had a little too much rum.", config.npcs["drunken_sailor"].description
    assert_equal 10, config.npcs["drunken_sailor"].hitpoints
  end

  def test_broken_destination
    assert_raises UnknownLocationError do
      c = {
        "items" => {
          "item" => { "name" => "name", "description" => "description", "type" => "weapon", "damage" => 1 },
        },
        "locations" => {
          "beach" => { "name" => "name", "description" => "description", "to" => ["nowhere"] },
        },
      }
      Configuration.new.parse_dict(c)
    end
  end

  def test_broken_item
    assert_raises UnknownItemError do
      c = {
        "items" => {
          "sword" => { "name" => "name", "description" => "description", "type" => "weapon", "damage" => 1 },
        },
        "locations" => {
          "beach" => { "name" => "name", "description" => "description", "items" => ["axe"] },
        },
        "npcs" => {
          "sailor" => { "name" => "sailor", "description" => "description", "hitpoints" => 10, "location" => "beach" },
        },
      }
      Configuration.new.parse_dict(c)
    end
  end

  def test_empty_config
    assert_raises MissingItemsError do
      Configuration.new.parse_dict({})
    end
  end

  def test_empty_items
    assert_raises MissingItemsError do
      Configuration.new.parse_dict({ "items" => {} })
    end
  end

  def test_empty_locations
    assert_raises MissingLocationsError do
      Configuration.new.parse_dict({
        "items" => {
          "item" => { "name" => "name", "description" => "description", "type" => "weapon", "damage" => 1 },
        },
        "locations" => {},
      })
    end
  end

  def test_empty_npcs
    assert_raises MissingNpcsError do
      Configuration.new.parse_dict({
        "items" => {
          "item" => { "name" => "name", "description" => "description", "type" => "weapon", "damage" => 1 },
        },
        "locations" => {
          "beach" => { "name" => "name", "description" => "description" },
        },
        "npcs" => {},
      })
    end
  end

  def test_missing_location
    assert_raises RuntimeError do
      Configuration.new.parse_dict({
        "locations" => {
          "beach" => {
            "name" => "name",
            "description" => "description",
            "to" => ["beach"],
          },
        },
        "items" => {
          "item" => {
            "name" => "name",
            "description" => "description",
            "type" => "weapon",
            "damage" => 1,
          },
        },
        "npcs" => {
          "npc" => {
            "name" => "name",
            "description" => "description",
            "hitpoints" => 10,
          },
        },
      })
    end
  end

  def test_unknown_npc_location_and_start
    config = {
      "items" => { "item" => { "name" => "name", "type" => "weapon", "damage" => 1 } },
      "locations" => { "beach" => { "name" => "name" } },
      "npcs" => { "npc" => { "name" => "name", "hitpoints" => 10, "location" => "nowhere" } },
    }
    assert_raises(UnknownLocationError) { Configuration.new.parse_dict(config) }
    config["npcs"]["npc"]["location"] = "beach"
    Configuration.new.parse_dict(config)
    assert_raises(UnknownLocationError) { Configuration.new.parse_dict(config.merge("start" => "nowhere")) }
  end

  def test_invalid_respawn
    ["soon", 0, -5].each do |respawn|
      config = { "items" => { "item" => { "name" => "name", "type" => "weapon", "respawn" => respawn } } }
      assert_raises(RuntimeError) { Configuration.new.parse_dict(config) }
    end
  end

  def world(**settings)
    {
      "items" => { "item" => { "name" => "name", "type" => "weapon" } },
      "locations" => { "beach" => { "name" => "name" } },
      "npcs" => { "npc" => { "name" => "name", "hitpoints" => 10, "location" => "beach" } },
      **settings.transform_keys(&:to_s),
    }
  end

  def test_settings
    config = Configuration.new
    config.parse_dict(world)
    assert_equal [false, 0.1], [config.pvp, config.item_loss_chance]
    config = Configuration.new
    config.parse_dict(world(pvp: true, item_loss_chance: 1))
    assert_equal [true, 1], [config.pvp, config.item_loss_chance]
    [{ pvp: "maybe" }, { pvp: nil }, { item_loss_chance: 10 }, { item_loss_chance: "10%" }].each do |bad|
      assert_raises(RuntimeError, bad.inspect) { Configuration.new.parse_dict(world(**bad)) }
    end
    [["hitpoints", 0], ["hitpoints", nil], ["damage", "2"], ["damage", -1], ["respawn", 0]].each do |key, value|
      bad = world
      bad["npcs"]["npc"][key] = value
      assert_raises(RuntimeError, key) { Configuration.new.parse_dict(bad) }
    end
  end

  def test_directions_safety_and_drops
    log = StringIO.new
    config = Configuration.new(logger: Logger.new(log))
    locations = {
      "a" => { "name" => "A", "to" => { "n" => "b", "southeast" => "c" }, "safe" => true },
      "b" => { "name" => "B", "to" => { "s" => "a" } },
      "c" => { "name" => "C", "to" => { "n" => "a" } },
    }
    npcs = { "npc" => { "name" => "name", "hitpoints" => 1, "location" => "a", "drops" => { "item" => 0.5 } } }
    config.parse_dict(world(locations: locations, npcs: npcs))
    assert_equal [["b", "n"], ["c", "se"]], config.locations["a"].exits.map { |e| [e.destination, e.direction] }
    assert_equal [true, false], %w[a b].map { |id| config.locations[id].safe? }
    assert_equal({ config.items["item"] => 0.5 }, config.npcs["npc"].drops)
    assert_equal 2, log.string.scan("the way back is").size # from a to c, and from c to a

    [[{ "to" => { "left" => "beach" } }, RuntimeError], [{ "to" => { "n" => "nowhere" } }, UnknownLocationError],
     [{ "safe" => "yes please" }, RuntimeError]].each do |fields, error|
      assert_raises(error) { Configuration.new.parse_dict(world(locations: { "beach" => { "name" => "name", **fields } })) }
    end
    [[{ "axe" => 0.5 }, UnknownItemError], [{ "item" => 50 }, RuntimeError]].each do |drops, error|
      bad = world
      bad["npcs"]["npc"]["drops"] = drops
      assert_raises(error) { Configuration.new.parse_dict(bad) }
    end
  end

  def test_roams
    [[[], nil], [["beach"], nil], [["nowhere"], UnknownLocationError], ["beach", RuntimeError], [nil, RuntimeError]].each do |roams, error|
      config = world
      config["npcs"]["npc"]["roams"] = roams
      parse = -> { Configuration.new.parse_dict(config) }
      error ? assert_raises(error, &parse) : parse.call
    end
  end

  def test_the_example_world
    log = StringIO.new
    config = Configuration.new(logger: Logger.new(log))
    config.parse(File.expand_path("../config/example.yaml", __dir__))
    refute_includes log.string, "WARN"

    # YAML could take n for "no".
    assert_equal %w[n e s], config.locations["garden"].exits.map(&:direction)
    config.locations.each_value do |location|
      location.exits.each do |way|
        back = config.locations[way.destination].exits.map(&:destination)
        assert_includes back, location.id, "no way back from #{way.destination}"
      end
    end
    assert_equal config.locations.keys.sort, reachable(config, config.start_location.id) { true }
    config.npcs.each do |id, npc|
      roams = npc.instance_variable_get(:@roams)
      next unless roams.is_a?(Array)
      assert_empty roams - reachable(config, npc.home.id) { |l| npc.goes_to?(l) }, "#{id} can't get everywhere it roams"
    end
  end

  def reachable(config, start, &allowed)
    found = [start]
    found.each { |id| found.concat(config.locations[id].destinations.select { |d| allowed.call(config.locations[d]) } - found) }
    found.sort
  end

  def test_pace_and_story
    config = Configuration.new
    config.parse_dict(world)
    assert_equal [10, 20.0..60.0, nil], [config.heal_seconds, config.roam_seconds, config.story]
    config.parse_dict(world(heal_seconds: 0.5, roam_seconds: [1, 1], story: "Once"))
    assert_equal [0.5, 1.0..1.0, "Once"], [config.heal_seconds, config.roam_seconds, config.story]
    [{ heal_seconds: 0 }, { heal_seconds: "slow" }, { roam_seconds: 5 }, { roam_seconds: [60, 20] }, { roam_seconds: [0, 1] }, { story: ["a"] }, { hint: ["a"] }].each do |bad|
      assert_raises(RuntimeError, bad.inspect) { Configuration.new.parse_dict(world(**bad)) }
    end
    [["Hello"], "Hello", [1]].zip([false, true, true]).each do |says, wrong|
      config = world
      config["npcs"]["npc"]["says"] = says
      parse = -> { Configuration.new.parse_dict(config) }
      wrong ? assert_raises(RuntimeError, &parse) : parse.call
    end
  end

  def test_names
    config = Configuration.new(logger: Logger.new(nil))
    config.parse_dict(world)
    assert_equal ["world", "world", nil], [config.id, config.name, config.summary]
    config.parse_dict(world(id: "old-garden", name: "The old garden", summary: "Weeds."))
    assert_equal ["old-garden", "The old garden", "Weeds."], [config.id, config.name, config.summary]
    [{ id: "" }, { id: "a b" }, { id: "../a" }, { id: 5 }, { name: " " }, { name: 5 }, { summary: ["a"] }].each do |bad|
      assert_raises(RuntimeError, bad.inspect) { Configuration.new(logger: Logger.new(nil)).parse_dict(world(**bad)) }
    end
  end
end
