require "minitest/autorun"
require "logger"
require_relative "../lib/muddle/configuration"
require_relative "../lib/muddle/muddle_engine"

class MuddleEngineTest < Minitest::Test
  class FakeClient
    attr_reader :events

    def initialize
      @events = []
      @closed = false
    end

    def deliver(event) = @events.push(event)
    def close = @closed = true
    def closed? = @closed
    def texts = @events.filter_map { |e| e[:text] }
    def last(type) = @events.reverse.find { |e| e[:type] == type }
  end

  WORLD = {
    "roam_seconds" => [5, 20],
    "items" => {
      "rusty_sword" => { "name" => "Rusty old sword", "description" => "Very rusty.", "type" => "weapon", "damage" => 1 },
    },
    "locations" => {
      "beach" => { "name" => "The beach", "description" => "Sand.", "to" => ["north_beach"], "items" => ["rusty_sword"] },
      "north_beach" => { "name" => "North beach", "description" => "More sand.", "to" => ["beach"] },
      "pit" => { "name" => "The pit", "description" => "Deep." },
    },
    "npcs" => {
      "sailor" => { "name" => "Drunken sailor", "description" => "Too much rum.", "hitpoints" => 10, "location" => "beach" },
      "parrot" => { "name" => "Parrot", "description" => "Loud.", "hitpoints" => 1, "location" => "north_beach" },
      "prisoner" => { "name" => "Prisoner", "description" => "Stuck.", "hitpoints" => 1, "location" => "pit" },
    },
  }.freeze

  def setup
    logger = Logger.new(nil)
    @configuration = Configuration.new(logger: logger)
    @configuration.parse_dict(WORLD)
    @engine = MuddleEngine.new(@configuration, logger: logger)
    @players = {}
  end

  def join(name)
    client = FakeClient.new
    @players[client] = Player.new(name.downcase, name, @engine.start_location)
    @engine.enter(@players[client], client)
    client
  end

  def command(client, text)
    @engine.command(@players[client], text)
  end

  def test_join_shows_the_start_location
    room = join("Anna").last("room")
    assert_equal "The beach", room[:name]
    assert_equal ["Rusty old sword"], room[:items]
    assert_equal ["Drunken sailor"], room[:characters]
    assert_equal [{ id: "north_beach", name: "North beach", direction: nil, closed: false }], room[:exits]
  end

  def test_moving_is_seen_by_others
    anna = join("Anna")
    bob = join("Bob")
    assert_includes anna.texts, "Bob appears."
    command(bob, "go north")
    assert_equal "North beach", bob.last("room")[:name]
    assert_includes anna.texts, "Bob leaves for: North beach."
    command(anna, "north beach")
    assert_equal ["Parrot", "Bob"], anna.last("room")[:characters]
    assert_includes bob.texts, "Anna arrives."
    command(anna, "go pit")
    assert_equal "You can't go there from here.", anna.texts.last
  end

  def test_say_only_reaches_the_same_location
    anna = join("Anna")
    bob = join("Bob")
    carol = join("Carol")
    command(carol, "go north_beach")
    command(anna, "say hello  there")
    command(anna, "'ahoy")
    assert_includes bob.texts, "Anna says: hello  there"
    assert_includes bob.texts, "Anna says: ahoy"
    refute carol.texts.any? { |t| t.include?("Anna says") }
  end

  def test_only_one_player_gets_the_sword
    anna = join("Anna")
    bob = join("Bob")
    command(anna, "get sword")
    command(bob, "get sword")
    assert_equal "You don't see that here.", bob.texts.last
    command(anna, "i")
    assert_equal "You are carrying:\n• Rusty old sword (in use)", anna.texts.last
    command(anna, "drop rusty")
    command(bob, "take the rusty old sword")
    assert_equal "You pick up: Rusty old sword.", bob.texts.last
  end

  def test_every_command_survives_odd_input
    anna = join("Anna")
    (MuddleEngine::COMMANDS - ["quit"]).each do |verb|
      ["", " ", " ???", " \u0000", " the", " \xff".dup, " " + "x" * 9999].each do |argument|
        before = anna.events.size
        command(anna, verb + argument)
        assert_operator anna.events.size, :>, before, "no answer to #{verb}#{argument[0, 9].inspect}"
      end
    end
    [nil, 5, [], {}, "\xff"].each { |text| command(anna, text) }
    command(anna, "remove Anna") # a private method, not a command
    assert_match(/don't know how/, anna.texts.last)
  end

  def test_quit_leaves_the_world_with_belongings
    anna = join("Anna")
    bob = join("Bob")
    command(anna, "get sword")
    command(anna, "quit")
    refute @engine.present?(@players[anna])
    assert_includes bob.texts, "Anna leaves."
    command(bob, "look")
    assert_empty bob.last("room")[:items]
    @engine.enter(@players[anna], anna)
    command(anna, "i")
    assert_equal "You are carrying:\n• Rusty old sword (in use)", anna.texts.last
  end

  def test_disconnected_players_fade_away
    anna = join("Anna")
    bob = join("Bob")
    @engine.disconnect(@players[anna], 0)
    @engine.tick(59)
    refute_includes bob.texts, "Anna fades away."
    @engine.tick(61)
    assert_includes bob.texts, "Anna fades away."
  end

  def test_all_npcs_roam_and_dead_ends_are_harmless
    moved = Hash.new(0)
    before = @configuration.npcs.transform_values(&:location)
    (0..100).each do |now|
      @engine.tick(now)
      @configuration.npcs.each do |id, npc|
        moved[id] += 1 unless npc.location.equal?(before[id])
        before[id] = npc.location
      end
    end
    assert_operator moved["sailor"], :>=, 4
    assert_operator moved["parrot"], :>=, 4
    assert_equal 0, moved["prisoner"]
  end

  def with_respawn(seconds)
    world = Marshal.load(Marshal.dump(WORLD))
    world["items"]["rusty_sword"]["respawn"] = seconds
    @configuration = Configuration.new(logger: Logger.new(nil))
    @configuration.parse_dict(world)
    @engine = MuddleEngine.new(@configuration, logger: Logger.new(nil))
  end

  def test_items_reappear
    with_respawn(100)
    beach = @configuration.locations["beach"]
    anna = join("Anna")
    @engine.tick(0)
    @engine.tick(500)
    assert_equal 1, beach.items.size
    command(anna, "get sword")
    @engine.tick(500)
    @engine.tick(599)
    assert_empty beach.items
    @engine.tick(600)
    assert_equal 1, beach.items.size
    assert_includes anna.texts, "Something catches your eye: Rusty old sword."
    command(anna, "get sword")
    command(anna, "i")
    assert_equal "You are carrying:\n• Rusty old sword (in use)\n• Rusty old sword", anna.texts.last
  end

  def test_copies_left_behind_disappear
    with_respawn(100)
    anna = join("Anna")
    command(anna, "get sword")
    @engine.tick(0)
    command(anna, "go north")
    command(anna, "drop sword")
    @engine.tick(50)
    command(anna, "get sword") # picking it up again resets the clock
    command(anna, "drop sword")
    @engine.tick(100)
    @engine.tick(199)
    assert_equal 1, @configuration.locations["north_beach"].items.size
    @engine.tick(200)
    assert_empty @configuration.locations["north_beach"].items
    assert_includes anna.texts, "Rusty old sword is gone."
    assert_equal 1, @configuration.locations["beach"].items.size
  end

  def test_unique_items_stay_where_they_are
    anna = join("Anna")
    command(anna, "get sword")
    @engine.tick(0)
    @engine.tick(1_000_000)
    assert_empty @configuration.locations["beach"].items
    command(anna, "drop sword")
    @engine.tick(9_000_000)
    assert_equal 1, @configuration.locations["beach"].items.size
  end

  def test_nobody_can_carry_everything
    with_respawn(1)
    anna = join("Anna")
    (0..40).each do |now|
      @engine.tick(now)
      command(anna, "get sword")
    end
    assert_equal MuddleEngine::MAX_CARRIED, @players[anna].inventory.size
    assert_equal "You can't carry any more.", anna.texts.last
  end

  def with_locations(locations)
    @configuration = Configuration.new(logger: Logger.new(nil))
    @configuration.parse_dict(WORLD.merge("locations" => locations, "npcs" => { "cat" => { "name" => "Cat", "hitpoints" => 1, "location" => "attic" } }))
    @engine = MuddleEngine.new(@configuration, logger: Logger.new(nil))
  end

  def test_directions
    with_locations(
      "hall" => { "name" => "Hall", "to" => { "n" => "garden", "e" => "north_wing", "up" => "attic" } },
      "garden" => { "name" => "Garden", "to" => { "s" => "hall" } },
      "north_wing" => { "name" => "North wing", "to" => { "w" => "hall" } },
      "attic" => { "name" => "Attic", "to" => { "d" => "hall" } },
    )
    anna = join("Anna")
    assert_equal %w[n e u], anna.last("room")[:exits].map { |e| e[:direction] }
    { "n" => "Garden", "S" => "Hall", "east" => "North wing", "go west" => "Hall", "u" => "Attic", "go down" => "Hall",
      "north" => "Garden", "go to s" => "Hall", "north wing" => "North wing", "go hall" => "Hall", "garden" => "Garden" }.each do |text, name|
      command(anna, text)
      assert_equal name, anna.last("room")[:name], text
    end
    ["n", "north", "sw", "go up"].each do |text|
      command(anna, text)
      assert_equal "You can't go there from here.", anna.texts.last, text
    end
    command(anna, "s")
    command(anna, "west") # there's nothing there
    assert_equal "Hall", anna.last("room")[:name]
  end

  def test_npcs_stay_where_they_belong
    path = { "a" => ["b"], "b" => ["a", "c"], "c" => ["b"] }
    world = WORLD.merge(
      "locations" => path.to_h { |id, to| [id, { "name" => id, "to" => to }] },
      "npcs" => { "cat" => ["a", "b"], "dog" => false, "bird" => true }.to_h { |id, roams| [id, { "name" => id, "hitpoints" => 1, "location" => "a", "roams" => roams }] },
    )
    @configuration = Configuration.new(logger: Logger.new(nil))
    @configuration.parse_dict(world)
    @engine = MuddleEngine.new(@configuration, logger: Logger.new(nil), random: Random.new(1))
    visited = Hash.new { |h, k| h[k] = [] }
    (0..1000).each do |now|
      @engine.tick(now)
      @configuration.npcs.each { |id, npc| visited[id] |= [npc.location.id] }
    end
    assert_equal({ "cat" => %w[a b], "dog" => %w[a], "bird" => %w[a b c] }, visited.transform_values(&:sort))
    @engine.restore({ "npcs" => { "dog" => "c", "cat" => "b" } }, {})
    assert_equal %w[a b], [@configuration.npcs["dog"], @configuration.npcs["cat"]].map { |n| n.location.id }
  end

  def test_talk
    @configuration = Configuration.new(logger: Logger.new(nil))
    npcs = Marshal.load(Marshal.dump(WORLD["npcs"]))
    npcs["sailor"]["says"] = ["Ahoy.", "Rum!"]
    npcs["parrot"]["location"] = "beach"
    @configuration.parse_dict(WORLD.merge("npcs" => npcs))
    @engine = MuddleEngine.new(@configuration, logger: Logger.new(nil))
    anna = join("Anna")
    bob = join("Bob")
    3.times { command(anna, "talk to sailor") }
    assert_equal ["Ahoy.", "Rum!", "Ahoy."].map { |t| "Drunken sailor says: #{t}" }, anna.texts.last(3)
    assert_equal "Anna talks to Drunken sailor.", bob.texts.last
    command(bob, "talk sailor") # starts at the beginning for everyone
    { "talk sailor" => nil, "talk parrot" => "Parrot doesn't answer.", "talk with anna" => "Just say something. Anna can hear you.",
      "talk to" => "Talk to who? Here you can talk to: Drunken sailor, Parrot.", "talk" => "Talk to who? Here you can talk to: Drunken sailor, Parrot.", "talk nobody" => "You don't see them here." }.each do |text, answer|
      command(bob, text)
      assert_equal answer, bob.texts.last, text if answer
    end
    assert_includes bob.texts, "Drunken sailor says: Ahoy."
    command(anna, "attack sailor")
    command(anna, "talk sailor")
    assert_equal "Drunken sailor is in no mood to talk.", anna.texts.last
  end

  def start_talking(npcs)
    world = Marshal.load(Marshal.dump(WORLD))
    npcs.each { |id| world["npcs"][id].merge!("location" => "beach", "says" => ["I am the #{id}."], "roams" => false) }
    (world["npcs"].keys - npcs).each { |id| world["npcs"][id]["location"] = "pit" }
    @configuration = Configuration.new(logger: Logger.new(nil))
    @configuration.parse_dict(world)
    @engine = MuddleEngine.new(@configuration, logger: Logger.new(nil))
    join("Anna")
  end

  def test_other_ways_to_talk
    anna = start_talking(["sailor"])
    ["talk", "talk to", "ask", "ask sailor", "ask the sailor about the lamp", "ask about rum", "speak with sailor",
     "hello", "Hi sailor", "greet the sailor"].each do |text|
      anna.events.clear
      command(anna, text)
      assert_equal ["Drunken sailor says: I am the sailor."], anna.texts, text
    end
    command(anna, "hello world")
    assert_equal "You say: Hello world", anna.texts.last
    bob = join("Bob")
    command(anna, "hello") # could be meant for Bob
    assert_equal "Anna says: Hello", bob.texts.last
    command(anna, "ask bob")
    assert_equal "Just say something. Bob can hear you.", anna.texts.last
  end

  def test_nobody_or_several_to_talk_to
    anna = start_talking([])
    { "talk" => "There is nobody here to talk to.", "hello" => "You say: Hello" }.each do |text, answer|
      command(anna, text)
      assert_equal answer, anna.texts.last
    end
    anna = start_talking(%w[sailor parrot])
    %w[talk hello].each do |text|
      command(anna, text)
      assert_equal "Talk to who? Here you can talk to: Drunken sailor, Parrot.", anna.texts.last
    end
  end
end
