require "minitest/autorun"
require "logger"
require "yaml"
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
    @engine = MuddleEngine.new(@configuration, max_players: 3, logger: logger)
  end

  def join(name)
    client = FakeClient.new
    @engine.receive(client, { "type" => "join", "name" => name }, 0)
    client
  end

  def command(client, text)
    @engine.receive(client, { "type" => "command", "text" => text }, 0)
  end

  def test_join_shows_the_start_location
    room = join("Anna").last("room")
    assert_equal "The beach", room[:name]
    assert_equal ["Rusty old sword"], room[:items]
    assert_equal ["Drunken sailor"], room[:characters]
    assert_equal [{ id: "north_beach", name: "North beach" }], room[:exits]
  end

  def test_join_refusals
    join("Anna")
    { "anna" => "name_taken", "PARROT" => "name_taken", "x" => "invalid_name", "a b" => "invalid_name",
     "<b>hi</b>" => "invalid_name", nil => "invalid_name", ["a"] => "invalid_name" }.each do |name, code|
      assert_equal code, join(name).last("error")[:code], name.inspect
    end
    join("Bob")
    join("Carol")
    assert_equal "full", join("Dave").last("error")[:code]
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
    assert_equal "You are carrying: Rusty old sword.", anna.texts.last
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

  def test_quit_leaves_belongings_behind
    anna = join("Anna")
    bob = join("Bob")
    command(anna, "get sword")
    command(anna, "quit")
    assert anna.closed?
    assert_includes bob.texts, "Anna leaves."
    command(bob, "look")
    assert_equal ["Rusty old sword"], bob.last("room")[:items]
    refute join("Anna").last("error")
  end

  def test_resume_keeps_the_player
    anna = join("Anna")
    command(anna, "get sword")
    token = anna.last("welcome")[:token]
    @engine.disconnect(anna, 0)
    @engine.tick(59)
    back = FakeClient.new
    @engine.receive(back, { "type" => "resume", "token" => token }, 59)
    @engine.tick(500)
    command(back, "i")
    assert_equal "You are carrying: Rusty old sword.", back.texts.last
  end

  def test_resume_takes_over_from_the_old_connection
    old = join("Anna")
    new = FakeClient.new
    @engine.receive(new, { "type" => "resume", "token" => old.last("welcome")[:token] }, 0)
    assert old.closed?
    assert old.last("closed")
    @engine.disconnect(old, 0)
    @engine.tick(500)
    command(new, "who")
    assert_equal "Playing now: Anna.", new.texts.last
  end

  def test_disconnected_players_fade_away
    anna = join("Anna")
    bob = join("Bob")
    @engine.disconnect(anna, 0)
    @engine.tick(61)
    assert_includes bob.texts, "Anna fades away."
    late = FakeClient.new
    @engine.receive(late, { "type" => "resume", "token" => anna.last("welcome")[:token] }, 61)
    assert_equal "unknown_session", late.last("error")[:code]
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

  # A new engine as after a restart, by way of YAML like the real thing.
  def restart(world = WORLD, now: 1000)
    state = YAML.safe_load(YAML.dump(@engine.state))
    @configuration = Configuration.new(logger: Logger.new(nil))
    @configuration.parse_dict(world)
    @engine = MuddleEngine.new(@configuration, logger: Logger.new(nil))
    @engine.restore(state, now)
  end

  def resume(client, now)
    FakeClient.new.tap do |back|
      @engine.receive(back, { "type" => "resume", "token" => client.last("welcome")[:token] }, now)
    end
  end

  def test_restart_keeps_players_items_and_npcs
    anna = join("Null") # a name that YAML could misread
    command(anna, "get sword")
    command(anna, "go north")
    @configuration.npcs["parrot"].location = @configuration.locations["beach"]
    before = @engine.state
    restart
    assert_equal before, @engine.state
    refute_includes YAML.dump(before), anna.last("welcome")[:token]

    back = resume(anna, 1050)
    assert_equal "North beach", back.last("room")[:name]
    assert_equal "Null", back.last("welcome")[:name]
    command(back, "i")
    assert_equal "You are carrying: Rusty old sword.", back.texts.last
  end

  def test_players_who_do_not_return_after_a_restart_drop_their_things
    command(join("Anna"), "get sword")
    restart
    @engine.tick(1059)
    assert_empty @configuration.locations["beach"].items
    @engine.tick(1061)
    assert_equal ["rusty_sword"], @configuration.locations["beach"].items.map(&:id)
    refute join("Anna").last("error")
  end

  def test_restart_with_a_changed_world
    anna = join("Anna")
    command(anna, "go north")
    bob = join("Bob")
    command(bob, "get sword")
    world = Marshal.load(Marshal.dump(WORLD))
    world["items"]["lamp"] = { "name" => "Lamp", "type" => "weapon", "damage" => 0 }
    world["locations"].delete("north_beach")
    world["locations"]["beach"].merge!("to" => ["pit"], "items" => ["lamp", "rusty_sword", "rusty_sword"])
    world["npcs"].delete("sailor")
    world["npcs"]["parrot"]["location"] = "pit"
    restart(world)

    assert_equal "The beach", resume(anna, 1001).last("room")[:name]
    back = resume(bob, 1001)
    assert_equal ["Lamp", "Rusty old sword"], back.last("room")[:items]
    command(back, "i")
    assert_equal "You are carrying: Rusty old sword.", back.texts.last
    assert_equal "pit", @configuration.npcs["parrot"].location.id
  end
end
