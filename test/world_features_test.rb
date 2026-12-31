require_relative "adventure_test"

# Things that worlds can be made of, apart from what AdventureTest covers.
class WorldFeaturesTest < Minitest::Test
  FakeClient = AdventureTest::FakeClient
  FixedRandom = AdventureTest::FixedRandom

  WORLD = {
    "roam_seconds" => [1000, 1000],
    "item_loss_chance" => 0,
    "items" => {
      "iron" => { "name" => "Iron key" }, "master" => { "name" => "Master key" }, "boots" => { "name" => "Boots" },
      "crown" => { "name" => "Crown", "value" => 30 }, "coin" => { "name" => "Coin", "value" => 5, "respawn" => 10 },
      "badge" => { "name" => "Badge" }, "scroll" => { "name" => "Scroll" }, "beer" => { "name" => "Beer", "type" => "food", "heals" => 5, "respawn" => 10, "limit" => 2 },
    },
    "locations" => {
      "hall" => {
        "name" => "Hall", "treasury" => true, "items" => %w[iron master boots crown coin badge scroll],
        "to" => { "n" => "vault", "e" => "slope", "s" => "lake", "w" => "gorge" }, "locked" => { "n" => %w[iron master] },
        "to_after" => { "location/lake/drink" => { "w" => "bridge", "u" => "attic" }, "item/boots" => { "e" => nil } },
        "uses" => { "scroll" => { "text" => "The end.", "score" => 35, "otherwise" => "Not yet.", "phrases" => ["read scroll"] } },
      },
      "vault" => { "name" => "Vault", "to" => { "s" => "hall" } },
      "slope" => { "name" => "Slope", "to" => { "w" => "hall" },
                   "enter" => { "slide" => { "from" => "hall", "unless" => "item/badge", "text" => "Whoosh!", "damage" => 3, "to" => "ditch" } } },
      "ditch" => { "name" => "Ditch", "to" => { "u" => "slope", "w" => "hall" },
                   "enter" => { "splash" => { "text" => "Splash!", "once" => true } } },
      "lake" => {
        "name" => "Lake", "to" => { "n" => "hall" },
        "actions" => {
          "drink" => { "text" => "Magic!", "once" => true, "phrases" => ["drink", "drink water"], "note" => "Magic water." },
          "drink_again" => { "text" => "Just water.", "heals" => 5, "phrases" => ["drink water"] },
          "swim" => { "text" => "Refreshing.", "if" => ["item/boots", "location/lake/drink"], "otherwise" => "Not like this." },
        },
      },
      "gorge" => { "name" => "Gorge", "to" => { "e" => "hall" }, "enter" => { "fall" => { "text" => "Aaah!", "damage" => 100 } } },
      "bridge" => { "name" => "Bridge", "to" => { "e" => "hall" } },
      "attic" => { "name" => "Attic", "items" => %w[beer beer beer], "to" => { "d" => "hall" } },
    },
    "npcs" => {
      "guard" => { "name" => "Guard", "hitpoints" => 5, "location" => "vault", "roams" => false, "aggressive" => true,
                   "aggressive_unless" => ["item/badge"],
                   "wants" => { "coin" => { "says" => "Go.", "if" => "item/crown", "otherwise" => "Kneel first.", "to" => "lake" } } },
    },
  }.freeze

  def setup
    @configuration = Configuration.new(logger: Logger.new(nil))
    @configuration.parse_dict(WORLD)
    @engine = MuddleEngine.new(@configuration, logger: Logger.new(nil), random: FixedRandom.new)
    @anna = join("Anna")
  end

  def join(name)
    player = Player.new(name.downcase, name, @configuration.start_location)
    @engine.enter(player, FakeClient.new)
    player
  end

  # Runs commands and returns everything they tell.
  def tell(player, *commands)
    player.client.events.clear
    commands.each { |text| @engine.command(player, text) }
    player.client.texts
  end

  def exits(player)
    @engine.command(player, "look")
    player.client.room[:exits].to_h { |e| [e[:direction], e[:id]] }
  end

  def test_one_of_several_keys_is_enough
    assert_match(/closed/, tell(@anna, "n").last)
    assert_includes tell(@anna, "get master", "n"), "You open the way with: Master key."
    assert_equal "vault", @anna.location.id
    assert_equal ["No need, carrying it is enough."], tell(@anna, "s", "drop master", "get iron", "use iron").last(1)
  end

  def test_exits_change_for_those_who_did_something
    bob = join("Bob")
    assert_equal({ "n" => "vault", "e" => "slope", "s" => "lake", "w" => "gorge" }, exits(@anna))
    assert_equal ["You can't go there from here."], tell(@anna, "u")
    tell(@anna, "s", "drink", "n")
    assert_equal({ "n" => "vault", "e" => "slope", "s" => "lake", "w" => "bridge", "u" => "attic" }, exits(@anna))
    assert_equal "gorge", exits(bob)["w"]
    tell(@anna, "attic")
    assert_equal "attic", @anna.location.id
  end

  def test_exits_change_for_those_who_carry_something
    tell(@anna, "get boots")
    refute_includes exits(@anna), "e"
    assert_equal ["You can't go there from here."], tell(@anna, "e")
    tell(@anna, "drop boots")
    assert_includes exits(@anna), "e"
  end

  def test_places_that_send_people_on
    texts = tell(@anna, "e")
    assert_equal ["Whoosh!", "That costs you 3 health. Your health is 17 of 20.", "Splash!"], texts
    assert_equal ["Ditch"], @anna.client.events.select { |e| e[:type] == "room" }.map { |e| e[:name] }
    assert_empty tell(@anna, "u"), "only for those who come from the hall"
    assert_equal "slope", @anna.location.id
    refute_includes tell(@anna, "w", "e"), "Splash!"
    tell(@anna, "w", "get badge", "e")
    assert_equal "slope", @anna.location.id
  end

  def test_a_fall_can_be_too_much
    bob = join("Bob")
    texts = tell(@anna, "w")
    assert_includes texts, "Aaah!"
    assert_includes texts, "Everything goes dark. Some time later, you wake up."
    assert_equal ["hall", 20], [@anna.location.id, @anna.hitpoints]
    assert_includes bob.client.texts, "Anna wakes up here, looking confused."
  end

  def test_actions
    @anna.hitpoints = 10
    assert_equal ["Not like this."], tell(@anna, "s", "swim")
    assert_equal ["Magic!", "(You add something to your journal. Type journal to read it.)"], tell(@anna, "drink the water")
    assert_equal ["Just water."], tell(@anna, "drink water")
    assert_equal 15, @anna.hitpoints
    assert_equal ["You have already done that."], tell(@anna, "drink")
    assert_equal ["Not like this."], tell(@anna, "swim")
    assert_equal "Refreshing.", tell(@anna, "n", "get boots", "s", "swim").last
  end

  def test_nobody_can_stock_up
    bob = join("Bob")
    [@anna, bob].each { |player| player.location = @configuration.locations["attic"] }
    assert_equal ["You pick up: Beer.", "You pick up: Beer.", "You have enough of those: Beer."], tell(@anna, "get beer", "get beer", "get beer")
    tell(bob, "get beer")
    assert_equal ["Anna has enough of those: Beer."], tell(bob, "give beer to anna")
    @anna.hitpoints = 5
    tell(@anna, "drink beer")
    assert_equal ["You give Anna: Beer."], tell(bob, "give beer to anna")
  end

  def test_treasure
    assert_equal ["Your treasures are worth 0 of 35."], tell(@anna, "score")
    tell(@anna, "get crown", "get scroll")
    assert_equal ["Your treasures are worth 30 of 35."], tell(@anna, "score")
    assert_equal ["Not yet."], tell(@anna, "read scroll")
    assert_equal ["You put it with your treasures: Crown.", "Your treasures are worth 30 of 35."], tell(@anna, "drop crown")
    assert(@configuration.start_location.items.any? { |i| i.id == "crown" }, "others can find it too")
    assert_equal ["You drop: Crown."], tell(@anna, "get crown", "drop crown").last(1), "it counts only once"
    tell(@anna, "get coin")
    assert_equal ["Your treasures are worth 35 of 35."], tell(@anna, "score")
    assert_equal ["The end."], tell(@anna, "read scroll")
    assert_includes tell(@anna, "help").last, "score:"
    assert_equal ["Your treasures are worth 0 of 35."], tell(join("Bob"), "score")
  end

  def test_npcs_can_have_conditions
    tell(@anna, "get coin", "get iron", "n")
    assert_equal ["Guard says: Kneel first."], tell(@anna, "give coin to guard")
    assert(@anna.meets?("item/coin"))
    tell(@anna, "s", "get crown", "n", "give coin to guard")
    refute(@anna.meets?("item/coin"))
    assert_equal "lake", @anna.location.id
  end

  def test_some_people_are_left_alone
    tell(@anna, "get iron", "get badge", "n")
    @engine.tick(0)
    @engine.tick(60)
    assert_nil @configuration.npcs["guard"].target
    tell(@anna, "drop badge")
    @engine.tick(61)
    @engine.tick(70)
    assert_same @anna, @configuration.npcs["guard"].target
  end

  def test_mistakes
    {
      "to_after" => { "location/hall/nothing" => { "u" => "attic" } },
      "locked" => { "n" => [] },
      "enter" => { "x" => { "to" => "nowhere" } },
      "actions" => { "x" => {} },
      "uses" => { "iron" => { "text" => "x", "if" => "item/unknown" } },
      "treasury" => "yes",
    }.each do |setting, value|
      hall = WORLD["locations"]["hall"].merge(setting => value)
      world = WORLD.merge("locations" => WORLD["locations"].merge("hall" => hall))
      assert_raises(RuntimeError, UnknownLocationError, setting) { Configuration.new(logger: Logger.new(nil)).parse_dict(world) }
    end
    hall = WORLD["locations"]["hall"].merge("actions" => { "same" => { "text" => "x" } }, "enter" => { "same" => { "text" => "x" } })
    assert_raises(RuntimeError) { Configuration.new(logger: Logger.new(nil)).parse_dict(WORLD.merge("locations" => WORLD["locations"].merge("hall" => hall))) }
  end
end
