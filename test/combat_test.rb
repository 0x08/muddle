require "minitest/autorun"
require "logger"
require_relative "../lib/muddle/configuration"
require_relative "../lib/muddle/muddle_engine"

class CombatTest < Minitest::Test
  class FakeClient
    attr_reader :texts, :rooms

    def initialize
      @texts = []
      @rooms = []
    end

    def deliver(event)
      @texts << event[:text] if event[:text]
      @rooms << event[:name] if event[:type] == "room"
    end
  end

  # Blows always hit (or miss) and do the least damage.
  class FixedRandom
    attr_accessor :value

    def initialize = @value = 0.0

    def rand(limit = nil)
      case limit
      when nil then @value
      when Range then limit.begin
      else 0
      end
    end
  end

  def setup
    start
  end

  def start(**settings)
    @configuration = Configuration.new(logger: Logger.new(nil))
    @configuration.parse_dict(
      "heal_seconds" => 5,
      "items" => {
        "sword" => { "name" => "Sword", "type" => "weapon", "damage" => 3 },
        "stick" => { "name" => "Stick", "type" => "weapon", "damage" => 1 },
      },
      "locations" => {
        "beach" => { "name" => "Beach", "to" => ["cave"] },
        "cave" => { "name" => "Cave", "to" => ["beach"], "items" => ["stick", "sword"] },
      },
      "npcs" => {
        "sailor" => { "name" => "Sailor", "hitpoints" => 10, "location" => "cave", "respawn" => 50 },
        "crab" => { "name" => "Crab", "hitpoints" => 3, "damage" => 4, "location" => "cave" },
      },
      **settings.transform_keys(&:to_s),
    )
    @random = FixedRandom.new
    @engine = MuddleEngine.new(@configuration, logger: Logger.new(nil), random: @random)
    @sailor = @configuration.npcs["sailor"]
    @crab = @configuration.npcs["crab"]
  end

  def join(name)
    player = Player.new(name.downcase, name, @configuration.locations["cave"])
    @engine.enter(player, FakeClient.new)
    player
  end

  def texts(player) = player.client.texts

  # Ticks twice a second, like the server.
  def pass(from, to)
    from.step(to, 0.5) { |now| @engine.tick(now) }
  end

  def test_a_fight_to_the_end
    anna = join("Anna")
    bob = join("Bob")
    @engine.command(anna, "attack sailor")
    assert_includes texts(bob), "Anna attacks Sailor!"
    pass(0, 1.5)
    assert_equal [9, 19], [@sailor.hitpoints, anna.hitpoints]
    pass(2, 18)
    assert_nil @sailor.location
    assert_includes texts(anna), "You have defeated Sailor!"
    assert_includes texts(bob), "Anna has defeated Sailor!"
    refute texts(bob).any? { |t| t.include?("hit") }
    assert_nil anna.target
    refute @engine.state["npcs"].key?("sailor")

    pass(18.5, 67.5)
    assert_nil @sailor.location
    pass(68, 68)
    assert_equal ["Cave", 10], [@sailor.location.name, @sailor.hitpoints]
  end

  def test_the_best_weapon_counts
    anna = join("Anna")
    @engine.command(anna, "get stick")
    @engine.command(anna, "get sword")
    @engine.command(anna, "kill sailor")
    pass(0, 0)
    assert_equal 6, @sailor.hitpoints
  end

  def test_misses
    @random.value = 0.9
    anna = join("Anna")
    @engine.command(anna, "attack sailor")
    pass(0, 5)
    assert_equal [10, 20], [@sailor.hitpoints, anna.hitpoints]
    assert_includes texts(anna), "You miss Sailor."
    assert_includes texts(anna), "Sailor misses you."
  end

  def test_restarting_a_fight_gives_no_extra_blows
    anna = join("Anna")
    [0, 0.5, 1, 1.5].each do |now|
      @engine.command(anna, "attack sailor")
      @engine.tick(now)
      @engine.command(anna, "go beach")
      @engine.command(anna, "go cave")
    end
    assert_equal 9, @sailor.hitpoints
  end

  def test_walking_away_ends_the_fight_and_health_returns
    anna = join("Anna")
    @engine.command(anna, "attack crab")
    pass(0, 0)
    assert_equal 15, anna.hitpoints
    @engine.command(anna, "go beach")
    pass(0.5, 4)
    assert_equal 15, anna.hitpoints
    assert_nil @crab.target
    pass(4.5, 30)
    assert_equal 20, anna.hitpoints
    assert_equal 1, texts(anna).count("You feel healthy again.")
  end

  def defeat_by_crab
    anna = join("Anna")
    @engine.command(anna, "get stick")
    @engine.command(anna, "get sword")
    @crab.hitpoints = 1000
    @engine.command(anna, "attack crab")
    pass(0, 6)
    anna
  end

  def test_defeated_players_wake_up_at_the_start
    start(item_loss_chance: 0)
    anna = defeat_by_crab
    assert_equal ["Beach", 20, nil], [anna.location.name, anna.hitpoints, anna.target]
    assert_equal "Beach", anna.client.rooms.last
    assert_equal 2, anna.inventory.size
    assert_nil @crab.target
  end

  def test_defeated_players_can_lose_one_item_where_they_fell
    start(item_loss_chance: 1)
    anna = defeat_by_crab
    assert_equal ["Sword"], anna.inventory.map(&:name)
    assert_equal ["Stick"], @configuration.locations["cave"].items.map(&:name)
    assert_includes texts(anna), "You lost something in the fight: Stick."
  end

  def test_the_chance_of_losing_an_item_is_as_configured
    start(start: "cave")
    random = Random.new(1)
    @engine = MuddleEngine.new(@configuration, logger: Logger.new(nil), random: random)
    anna = join("Anna")
    lost = 2000.times.count do
      @engine.command(anna, "get sword")
      @engine.send(:wake_up, anna)
      anna.inventory.empty?
    end
    assert_in_delta 200, lost, 45
  end

  def test_defeat_in_the_start_location_ends_the_fight
    start(start: "cave")
    anna = defeat_by_crab
    assert_equal "Cave", anna.location.name
    pass(6.5, 20)
    assert_equal 20, anna.hitpoints
  end

  def test_players_cannot_attack_each_other_by_default
    anna = join("Anna")
    bob = join("Bob")
    @engine.command(anna, "attack bob")
    pass(0, 5)
    assert_includes texts(anna), "You can't attack other players in this world."
    assert_equal [20, nil], [bob.hitpoints, bob.target]
    @engine.command(anna, "attack anna")
    assert_equal "You don't see them here.", texts(anna).last
  end

  def test_pvp
    start(pvp: true)
    anna = join("Anna")
    bob = join("Bob")
    @engine.command(anna, "get sword")
    @engine.command(anna, "attack bob")
    assert_includes texts(bob), "Anna attacks you!"
    pass(0, 0)
    assert_equal [19, 16], [anna.hitpoints, bob.hitpoints] # Bob hits back
    pass(0.5, 8)
    assert_includes texts(anna), "You have defeated Bob!"
    assert_equal ["Beach", 20], [bob.location.name, bob.hitpoints]
    assert_nil anna.target
  end

  def test_disconnected_players_are_left_alone
    start(pvp: true)
    anna = join("Anna")
    bob = join("Bob")
    @engine.command(anna, "attack crab")
    @engine.command(bob, "attack anna")
    @engine.disconnect(anna, 0)
    pass(0, 10)
    assert_equal 20, anna.hitpoints
    assert_nil bob.target
    @engine.command(bob, "attack anna")
    assert_match(/wouldn't be fair/, texts(bob).last)
  end

  def test_npcs_turn_to_the_next_attacker
    anna = join("Anna")
    bob = join("Bob")
    @engine.command(anna, "attack sailor")
    @engine.command(bob, "attack sailor")
    @engine.tick(0)
    @engine.command(anna, "quit")
    pass(0.5, 4)
    assert_same bob, @sailor.target
    assert_operator bob.hitpoints, :<, 20
    assert_equal "cave", @sailor.location.id # doesn't wander off meanwhile
  end

  def test_look_shows_the_condition
    anna = join("Anna")
    @engine.command(anna, "look crab")
    assert_equal "You see nothing special. Crab looks unhurt.", texts(anna).last
    @crab.hitpoints = 1
    @engine.command(anna, "look crab")
    assert_equal "You see nothing special. Crab is wounded.", texts(anna).last
  end

  def test_safe_locations
    start(pvp: true)
    cave = @configuration.locations["cave"]
    def cave.safe? = true
    anna = join("Anna")
    bob = join("Bob")
    ["attack bob", "attack crab"].each do |text|
      @engine.command(anna, text)
      assert_equal "This is a safe place. Nobody can fight here.", texts(anna).last
    end
    pass(0, 3)
    assert_equal [20, 20, 3], [anna.hitpoints, bob.hitpoints, @crab.hitpoints]
  end

  def test_npcs_drop_items
    { 0 => 0, 1 => 1 }.each do |chance, count|
      start(npcs: { "crab" => { "name" => "Crab", "hitpoints" => 1, "location" => "cave", "drops" => { "sword" => chance } } })
      items = @configuration.locations["cave"].items
      anna = join("Anna")
      @engine.command(anna, "attack crab")
      pass(0, 0.5)
      assert_equal 2 + count, items.size
      assert_equal count, texts(anna).count("Crab drops: Sword.")
      assert_equal 2 + count, @engine.state["items"].size # each has its own key
      assert_equal count, @engine.state["items"].values.count { |i| i["copy_of"] == "sword" }
      pass(1, 299)
      assert_equal 2 + count, items.size
      @engine.tick(302)
      assert_equal 2, items.size # the configured ones are unique and stay
    end
  end

  def test_fighting_on_against_the_next_attacker
    start(npcs: {
            "bat" => { "name" => "Bat", "hitpoints" => 2, "location" => "cave", "aggressive" => true },
            "hound" => { "name" => "Hound", "hitpoints" => 6, "location" => "cave", "aggressive" => true },
          })
    anna = join("Anna")
    pass(0, 30)
    assert_includes texts(anna), "You have defeated Bat!"
    assert_includes texts(anna), "You turn to Hound."
    assert_includes texts(anna), "You have defeated Hound!"
    assert_nil anna.target
    assert_equal "Cave", anna.location.name
  end

  def test_returning_to_a_fight
    anna = join("Anna")
    @engine.command(anna, "attack sailor")
    @engine.tick(0)
    @engine.command(anna, "go beach")
    @engine.command(anna, "go cave") # before the sailor notices
    pass(0.5, 3)
    assert_same @sailor, anna.target
    assert_equal 8, @sailor.hitpoints
  end

  def test_npcs_recover_after_winning
    anna = join("Anna")
    @crab.hitpoints = 2
    @engine.send(:defeat, anna, @crab, 0)
    assert_equal 3, @crab.hitpoints

    bob = join("Bob")
    @crab.hitpoints = 2
    bob.target = @crab # still at it
    @engine.send(:defeat, join("Cleo"), @crab, 0)
    assert_equal 2, @crab.hitpoints
  end
end
