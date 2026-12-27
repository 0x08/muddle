require "minitest/autorun"
require "logger"
require_relative "../lib/muddle/configuration"
require_relative "../lib/muddle/muddle_engine"

class AdventureTest < Minitest::Test
  class FakeClient
    attr_reader :events

    def initialize = @events = []
    def deliver(event) = @events << event
    def texts = @events.filter_map { |e| e[:text] }
    def room = @events.reverse.find { |e| e[:type] == "room" }
  end

  # Blows always hit and do the least damage.
  class FixedRandom
    def rand(limit = nil)
      case limit
      when nil then 0.0
      when Range then limit.begin
      else 0
      end
    end
  end

  WORLD = {
    "roam_seconds" => [1000, 1000],
    "items" => {
      "lamp" => { "name" => "Lamp", "type" => "light" },
      "key" => { "name" => "Key", "note" => "A key!" },
      "gem" => { "name" => "Gem" },
      "ring" => { "name" => "Ring", "note" => "A ring!" },
      "pie" => { "name" => "Pie", "type" => "food", "heals" => 5, "respawn" => 10 },
      "cake" => { "name" => "Cake", "type" => "food", "heals" => 5 },
      "vest" => { "name" => "Vest", "type" => "armor", "protection" => 2 },
      "shirt" => { "name" => "Shirt", "type" => "armor", "protection" => 1 },
    },
    "locations" => {
      "hall" => { "name" => "Hall", "to" => { "n" => "cave", "e" => "vault", "s" => "yard" }, "locked" => { "e" => "key" },
                  "items" => %w[lamp key gem pie cake vest shirt] },
      "cave" => { "name" => "Cave", "to" => { "s" => "hall", "w" => "vault" }, "dark" => true, "note" => "A cave!" },
      "vault" => { "name" => "Vault", "description" => "Shut.", "description_after" => { "location/vault/ring" => "Open." }, "to" => { "w" => "hall" },
                   "uses" => { "ring" => { "text" => "Click.", "phrases" => ["Press the button"], "once" => true, "title" => "the clicker", "announces" => "{player} clicked!", "note" => "Clicked!" } } },
      "yard" => { "name" => "Yard", "to" => { "n" => "hall", "s" => "shrine", "e" => "field" } },
      "field" => { "name" => "Field", "to" => { "w" => "yard" } },
      "shrine" => { "name" => "Shrine", "to" => { "n" => "yard" }, "safe" => true },
    },
    "npcs" => {
      "hermit" => { "name" => "Hermit", "hitpoints" => 5, "location" => "hall", "roams" => false,
                    "wants" => { "gem" => { "says" => "Shiny!", "gives" => ["ring"] } },
                    "says" => ["One.", "Two."], "says_after" => { "npc/hermit/gem" => ["Thanks!"], "location/vault/ring" => ["Click?", "Clack."] },
                    "description" => "Grumpy.", "description_after" => { "npc/hermit/gem" => "Happy." } },
    },
  }.freeze

  def setup
    start
  end

  def start(npcs: {})
    @configuration = Configuration.new(logger: Logger.new(nil))
    @configuration.parse_dict(WORLD.merge("npcs" => WORLD["npcs"].merge(npcs)))
    @engine = MuddleEngine.new(@configuration, logger: Logger.new(nil), random: FixedRandom.new)
  end

  def join(name, location = "hall")
    player = Player.new(name.downcase, name, @configuration.locations[location])
    @engine.enter(player, FakeClient.new)
    player
  end

  # Runs commands and returns the last answer.
  def command(player, *texts)
    texts.each { |text| @engine.command(player, text) }
    player.client.texts.last
  end

  def let_time_pass(from, to)
    from.step(to, 0.5) { |now| @engine.tick(now) }
  end

  def test_darkness
    anna = join("Anna")
    command(anna, "n")
    room = anna.client.room
    assert_equal ["Darkness", true, ["Hall"]], [room[:name], room[:dark], room[:exits].map { |e| e[:name] }]
    ["get lamp", "look bob", "attack bob", "talk bob"].each { |text| assert_match(/too dark/, command(anna, text), text) }
    refute_includes anna.notes, "location/cave"

    bob = join("Bob", "cave")
    refute_includes anna.client.texts, "Bob appears."
    command(bob, "say hello")
    assert_includes anna.client.texts, "Bob says: hello"
    command(bob, "s", "get lamp", "n")
    assert_equal ["Cave", ["Anna"]], [bob.client.room[:name], bob.client.room[:characters]]
    assert_includes anna.client.texts, "Bob arrives."
    command(anna, "look") # by the light of Bob
    assert_equal "Cave", anna.client.room[:name]
    assert_includes anna.notes, "location/cave"
    command(bob, "drop lamp", "s")
    command(anna, "look")
    assert_equal ["Lamp"], anna.client.room[:items]
  end

  def test_locked_exits
    anna = join("Anna")
    assert_equal [false, true, false], anna.client.room[:exits].map { |e| e[:closed] }
    assert_match(/The way to Vault is closed/, command(anna, "e"))
    assert_equal "Hall", anna.location.name
    command(anna, "get key", "look")
    assert_equal [false, false, false], anna.client.room[:exits].map { |e| e[:closed] }
    command(anna, "go vault")
    assert_includes anna.client.texts, "You open the way with: Key."
    command(anna, "drop key", "w")
    assert_equal "Hall", anna.location.name
  end

  def test_armor
    anna = join("Anna")
    command(anna, "get shirt", "get vest")
    assert_equal "You are carrying:\n• Shirt\n• Vest (in use)", command(anna, "i")
    assert_equal 2, anna.protection
    hermit = @configuration.npcs["hermit"]
    hermit.define_singleton_method(:damage) { 5 }
    command(anna, "attack hermit")
    @engine.tick(0)
    assert_equal 20 - (1 + 5 - 2), anna.hitpoints
    hermit.define_singleton_method(:damage) { 0 }
    @engine.tick(2)
    assert_equal 15, anna.hitpoints # never less than 1
  end

  def test_food
    anna = join("Anna")
    command(anna, "get pie", "get cake", "get gem")
    assert_match(/perfect health/, command(anna, "eat pie"))
    anna.hitpoints = 3
    assert_equal "You finish: Pie. Your health is 8 of 20.", command(anna, "eat pie")
    anna.hitpoints = 18
    assert_equal "You finish: Cake. Your health is 20 of 20.", command(anna, "use cake")
    anna.hitpoints = 3
    assert_match(/don't have anything/, command(anna, "drink gem"))
    assert_equal ["Gem"], anna.inventory.map(&:name)
    # The cake is unique, so it returns; the pie has its own way of doing that.
    assert_equal 1, anna.location.items.count { |i| i.id == "cake" }
    assert_equal 0, anna.location.items.count { |i| i.id == "pie" }
  end

  def test_hint_to_eat
    anna = join("Anna")
    hermit = @configuration.npcs["hermit"]
    hermit.hitpoints = 100
    hermit.define_singleton_method(:damage) { 4 }
    command(anna, "get pie", "attack hermit")
    let_time_pass(0, 1.5)
    assert_equal 15, anna.hitpoints
    assert_empty anna.client.texts.grep(/badly hurt/)
    let_time_pass(2, 5) # 10, and then 5
    assert_equal ["You are getting badly hurt. You could eat or drink something: Pie."], anna.client.texts.grep(/badly hurt/)
    command(anna, "eat pie")
    assert_equal 10, anna.hitpoints
  end

  def test_giving_and_using
    anna = join("Anna")
    bob = join("Bob")
    command(anna, "get gem", "get key", "get vest")
    { "give" => /Give what/, "give gem" => /Give what/, "give ring to hermit" => /aren't carrying/, "give gem to nobody" => /don't see/,
      "give vest to hermit" => /doesn't want/, "use gem" => /Nothing happens/, "use key" => /No need/, "use vest" => /No need/ }.each do |text, answer|
      assert_match answer, command(anna, text), text
    end
    command(anna, "give gem to hermit")
    assert_equal ["Hermit says: Shiny!", "You receive: Ring.", "(You add something to your journal.)"], anna.client.texts.last(3)
    assert_includes bob.client.texts, "Anna gives something to Hermit."
    assert_equal %w[Key Vest Ring], anna.inventory.map(&:name)
    assert_match(/Nothing happens/, command(anna, "use ring"))
    command(anna, "e", "use ring")
    assert_equal "the clicker", anna.title
    assert_includes anna.client.texts, "Click."
    assert_includes bob.client.texts, "Anna clicked!"
    assert_match(/already done/, command(anna, "use ring"))
    assert_equal "Playing now: Anna (the clicker), Bob.", command(anna, "who")
    assert_equal "In your journal:\n• A key!\n• A ring!\n• Clicked!", command(anna, "journal")
  end

  def test_phrases
    anna = join("Anna")
    assert_match(/don't know how/, command(anna, "press button"))
    command(anna, "get key", "get gem", "e")
    assert_match(/don't have what you need/, command(anna, "press button"))
    command(anna, "w", "give gem to hermit", "e", "PRESS  the button")
    assert_includes anna.client.texts, "Click."
    assert_includes anna.client.texts, "From now on you are known as Anna, the clicker."
    command(anna, "drop ring")
    assert_match(/already done/, command(anna, "press a button"))
    assert_match(/look around/, command(anna, "h"))
  end

  def test_npcs_react_to_what_players_did
    anna = join("Anna")
    bob = join("Bob")
    assert_equal "Hermit says: One.", command(anna, "talk hermit")
    command(anna, "get gem", "get key", "give gem to hermit")
    2.times { assert_equal "Hermit says: Thanks!", command(anna, "talk hermit") }
    assert_match(/\AHappy\./, command(anna, "look hermit"))
    assert_match(/\AGrumpy\./, command(bob, "look hermit"))
    command(anna, "e")
    assert_equal "Shut.", anna.client.room[:description]
    command(anna, "use ring", "look")
    assert_equal "Open.", anna.client.room[:description]
    command(anna, "w")
    assert_equal ["Click?", "Clack.", "Click?"].map { |line| "Hermit says: #{line}" }, 3.times.map { command(anna, "talk hermit") }
    assert_equal "Hermit says: One.", command(bob, "talk hermit") # everyone has their own story
  end

  def test_giving_to_players
    anna = join("Anna")
    bob = join("Bob")
    command(anna, "get key", "give key to bob")
    assert_empty anna.inventory
    assert_equal ["Key"], bob.inventory.map(&:name)
    assert_includes bob.client.texts, "Anna gives you: Key."
    assert_equal "In your journal:\n• A key!", command(bob, "j")
  end

  def wolf(**settings)
    { "wolf" => { "name" => "Wolf", "hitpoints" => 50, "location" => "yard", "roams" => false, **settings.transform_keys(&:to_s) } }
  end

  def test_aggressive_npcs
    start(npcs: wolf(aggressive: true))
    @engine.tick(0)
    anna = join("Anna")
    let_time_pass(0.5, 10)
    assert_equal 20, anna.hitpoints # not in sight
    command(anna, "s")
    let_time_pass(10.5, 13)
    assert_equal 20, anna.hitpoints
    let_time_pass(13.5, 14)
    assert_includes anna.client.texts, "Wolf attacks you!"
    assert_equal 19, anna.hitpoints
    assert_same @configuration.npcs["wolf"], anna.target
    command(anna, "n") # this one doesn't follow
    let_time_pass(14.5, 30)
    assert_equal ["Yard", nil], [@configuration.npcs["wolf"].location.name, @configuration.npcs["wolf"].target]
  end

  def test_followers
    start(npcs: wolf(follows: true))
    wolf = @configuration.npcs["wolf"]
    anna = join("Anna", "yard")
    @engine.tick(0)
    command(anna, "attack wolf", "n")
    let_time_pass(0.5, 2)
    assert_equal "Yard", wolf.location.name # a head start
    let_time_pass(2.5, 3)
    assert_equal "Hall", wolf.location.name
    assert_includes anna.client.texts, "Wolf has followed you!"
    assert_same wolf, anna.target
    command(anna, "get key", "e") # through a locked door
    let_time_pass(3.5, 30)
    assert_equal ["Yard", nil], [wolf.location.name, wolf.target] # and home again
  end

  def test_safe_locations_stop_followers
    start(npcs: wolf(follows: true, aggressive: true))
    anna = join("Anna", "yard")
    let_time_pass(0, 4)
    command(anna, "s")
    before = anna.hitpoints
    let_time_pass(4.5, 30)
    assert_equal "Yard", @configuration.npcs["wolf"].location.name
    assert_operator anna.hitpoints, :>=, before
  end

  def test_running_faster_than_a_follower
    start(npcs: wolf(follows: true))
    anna = join("Anna", "field")
    wolf = @configuration.npcs["wolf"]
    command(anna, "w", "attack wolf", "n", "n")
    let_time_pass(0, 10)
    assert_equal ["Yard", nil], [wolf.location.name, wolf.target]
  end

  def test_invalid_configurations
    [
      ["locations", { "locked" => { "w" => "key" } }], ["locations", { "locked" => { "n" => "nothing" } }], ["locations", { "dark" => "very" }],
      ["locations", { "uses" => { "key" => { "says" => "no text" } } }], ["locations", { "uses" => { "nothing" => { "text" => "" } } }],
      ["locations", { "uses" => { "key" => { "text" => "", "gives" => ["nothing"] } } }], ["locations", { "note" => 5 }], ["locations", { "description_after" => { "location/hall/key" => "Hi" } }],
      ["locations", { "description_after" => { "npc/hermit/gem" => 1 } }], ["npcs", { "description_after" => "Hi" }], ["locations", { "uses" => { "key" => { "text" => "", "phrases" => "press" } } }],
      ["npcs", { "says_after" => { "npc/hermit/key" => ["Hi"] } }], ["npcs", { "says_after" => { "npc/hermit/gem" => "Hi" } }], ["npcs", { "aggressive" => 1 }], ["npcs", { "follows" => "yes!" }], ["npcs", { "wants" => { "key" => "please" } }],
      ["items", { "type" => "food" }], ["items", { "type" => "armor", "protection" => 0 }], ["items", { "type" => "spaceship" }],
    ].each do |section, bad|
      world = Marshal.load(Marshal.dump(WORLD))
      world[section].values.first.merge!(bad)
      assert_raises(StandardError, bad.inspect) { Configuration.new(logger: Logger.new(nil)).parse_dict(world) }
    end
  end
end
