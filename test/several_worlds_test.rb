require_relative "lobby_test"

# The same as in LobbyTest, but with more than one world.
class SeveralWorldsTest < Minitest::Test
  FakeClient = LobbyTest::FakeClient
  SEA = LobbyTest::WORLD.merge("id" => "sea", "name" => "The sea", "summary" => "Wet.")
  HILL = {
    "id" => "hill", "name" => "The hill",
    "items" => { "stick" => { "name" => "Stick" }, "rusty_sword" => { "name" => "Shiny sword", "type" => "weapon", "damage" => 2 } },
    "locations" => { "top" => { "name" => "The top", "items" => ["stick", "rusty_sword"] } },
    "npcs" => { "goat" => { "name" => "Goat", "hitpoints" => 1, "location" => "top" } },
  }.freeze

  def setup = start(SEA, HILL)

  def start(*worlds, **options)
    @log = StringIO.new
    @engines = worlds.map do |world|
      configuration = Configuration.new(logger: Logger.new(nil))
      configuration.parse_dict(Marshal.load(Marshal.dump(world)))
      MuddleEngine.new(configuration, logger: Logger.new(nil), **options)
    end
    @lobby = Lobby.new(@engines, passwords: LobbyTest::FastPasswords, logger: Logger.new(@log))
  end

  def restart(*worlds)
    state = YAML.safe_load(YAML.dump(@lobby.state))
    start(*worlds)
    @lobby.restore(state, 0)
    state
  end

  def send_message(client, type, now: 0, **fields)
    @lobby.receive(client, { "type" => type, **fields.transform_keys(&:to_s) }, now)
    client
  end

  def log_in(name, type = "login") = send_message(FakeClient.new, type, account: name, password: "long enough")
  def resume(old) = send_message(FakeClient.new, "resume", token: old.last("welcome")[:token])
  def command(client, text) = send_message(client, "command", text: text)
  def play(client, name, world = nil) = send_message(client, "play", name: name, **{ world: world }.compact)

  def join(name, world)
    client = log_in(name, "register")
    send_message(client, "create", name: name)
    play(client, name, world)
  end

  def switch(client, name, world)
    command(client, "switch")
    client.events.select! { |e| e[:type] == "welcome" }
    play(client, name, world)
  end

  def carried(client) = command(client, "i").texts.last

  def admin(action, argument = nil)
    result = nil
    @lobby.administer({ "action" => action, "argument" => argument }, 0) { |r| result = r }
    result[:text]
  end

  def test_going_to_another_world_while_playing
    anna = join("Anna", "sea")
    assert_equal %w[sea hill], anna.last("welcome")[:worlds].map { |w| w[:id] }
    anna.events.clear
    send_message(anna, "travel", world: "hill")
    assert_equal "hill", anna.last("playing")[:world]
    assert_nil anna.last("menu")
    assert_equal [0, 1], log_in("Bob", "register").last("menu")[:worlds].map { |w| w[:online] }
    anna.events.clear
    send_message(anna, "travel", world: "hill")
    assert_empty anna.events, "already there"
    send_message(anna, "travel", world: "nowhere")
    assert_equal ["unknown_world", "hill"], [anna.last("error")[:code], anna.last("playing")[:world]]
    assert_match(/Playing now: Anna/, command(anna, "who").texts.last)
  end

  def test_the_menu
    anna = log_in("Anna", "register")
    send_message(anna, "create", name: "Anna")
    menu = anna.last("menu")
    assert_equal [{ id: "sea", name: "The sea", summary: "Wet.", online: 0 }, { id: "hill", name: "The hill", summary: nil, online: 0 }], menu[:worlds]
    assert_equal [{ name: "Anna", last: nil, places: {} }], menu[:characters]
    play(anna, "Anna", "hill")
    assert_equal({ type: "playing", name: "Anna", world: "hill" }, anna.last("playing"))
    assert_includes anna.texts, "Welcome to The hill, Anna. Type help to see what you can do."
    assert_equal [0, 1], log_in("Bob", "register").last("menu")[:worlds].map { |w| w[:online] }
    command(anna, "quit")
    assert_equal [{ name: "Anna", last: "hill", places: { "hill" => "The top" } }], anna.last("menu")[:characters]
    play(anna, "Anna", "moon")
    assert_includes anna.texts, "That world isn't here any more."
    assert_equal "menu", anna.events.last[:type]
    play(anna, "Anna") # an older page doesn't say which world
    assert_equal "hill", anna.last("playing")[:world]
  end

  def test_everything_stays_in_its_own_world
    anna = join("Anna", "sea")
    bob = join("Bob", "hill")
    command(anna, "get sword")
    command(anna, "say hello?")
    refute_includes bob.texts.join, "hello?"
    assert_equal "Playing now: Bob.", command(bob, "who").texts.last
    switch(anna, "Anna", "hill")
    assert_includes bob.texts, "Anna appears."
    assert_equal "Playing now: Anna, Bob.", command(anna, "who").texts.last
    assert_equal "You aren't carrying anything.", carried(anna)
    command(anna, "get stick")
    switch(anna, "Anna", "sea")
    assert_includes bob.texts, "Anna leaves."
    assert_includes carried(anna), "Rusty old sword"
    refute_includes carried(anna), "Stick"
    assert_equal({ online: 2, recent: 2 }, @lobby.statistics)
  end

  def test_restart
    anna = join("Anna", "sea")
    command(anna, "get sword")
    switch(anna, "Anna", "hill")
    command(anna, "get sword")
    before = restart(HILL, SEA)
    assert_equal before, @lobby.state
    anna = resume(anna)
    assert_equal "The top", anna.last("room")[:name]
    assert_includes carried(anna), "Shiny sword"
    switch(anna, "Anna", "sea")
    assert_includes carried(anna), "Rusty old sword"
  end

  def test_a_world_that_is_away_for_a_while
    anna = join("Anna", "hill")
    command(anna, "get stick")
    before = restart(SEA)
    assert_match(/world hill isn't here/, @log.string)
    anna = resume(anna)
    assert_equal ["sea"], anna.last("menu")[:worlds].map { |w| w[:id] }
    play(anna, "Anna")
    assert_equal "The beach", anna.last("room")[:name]
    assert_equal before["worlds"]["hill"], @lobby.state["worlds"]["hill"]
    restart(SEA, HILL)
    anna = log_in("Anna")
    play(anna, "Anna", "hill")
    assert_includes carried(anna), "Stick"
  end

  def test_entirely_other_worlds_are_refused
    join("Anna", "sea")
    error = assert_raises(RuntimeError) { restart(HILL.merge("id" => "other")) }
    assert_match(/sea, hill.*other/, error.message)
    start(SEA)
    join("Anna", "sea")
    assert_raises(RuntimeError) { restart(HILL.merge("id" => "sea")) }
  end

  def test_names
    anna = join("Anna", "sea")
    %w[parrot GOAT].each { |name| assert_equal "name_taken", send_message(log_in("Bob#{name}", "register"), "create", name: name).error }
    switch(anna, "Anna", "hill")
    command(anna, "quit")
    send_message(anna, "rename", name: "Anna", to: "Hanna")
    %w[sea hill].each do |world|
      play(anna, "Hanna", world)
      assert_equal "Playing now: Hanna.", command(anna, "who").texts.last
      command(anna, "quit")
    end
  end

  def test_a_full_world
    start(SEA, HILL, max_players: 1)
    anna = join("Anna", "sea")
    bob = join("Bob", "hill")
    switch(bob, "Bob", "sea")
    assert_includes bob.texts, "The world is full. Try again later."
    play(bob, "Bob", "hill")
    assert_equal "The top", bob.last("room")[:name]
    # Being in one world doesn't make room in the other.
    @lobby.disconnect(bob, 0)
    bob = log_in("Bob")
    play(bob, "Bob", "sea")
    assert_includes bob.texts, "The world is full. Try again later."
    command(anna, "quit")
    play(bob, "Bob", "sea")
    assert_equal "The beach", bob.last("room")[:name]
  end

  def test_a_broken_world_does_not_stop_the_others
    anna = join("Anna", "hill")
    @engines.first.define_singleton_method(:tick) { |_| raise "Oops" }
    ticks = 0
    @engines.last.define_singleton_method(:tick) { |_| ticks += 1 }
    @lobby.tick(1)
    assert_equal 1, ticks
    assert_match(/world sea failed: .*Oops/, @log.string)
    refute anna.closed?
  end

  def test_administration
    anna = join("Anna", "sea")
    command(anna, "get sword")
    command(anna, "bug wet feet")
    switch(anna, "Anna", "hill")
    command(anna, "get stick")
    command(anna, "bug steep")
    join("Bob", "hill")
    log_in("Carol", "register").then { |carol| send_message(carol, "create", name: "Carol") }
    text = admin("accounts")
    assert_match(/^Anna .*\n    Anna: The sea; in The beach; .*\n    Anna: The hill; in The top; /, text)
    assert_match(/Carol: never entered a world/, text)
    assert_match(/\A#1 .* in sea\/beach .*wet feet\n#2 .* in hill\/top .*steep\z/m, admin("bugs"))
    restart(SEA, HILL)
    assert_equal "Closed #1: wet feet", admin("close-bug", "1")
    assert_match(/\A#2 /, admin("bugs"))
    admin("delete", "Anna")
    assert_equal %w[Bob Carol], @lobby.state["accounts"].keys
    # What Anna had can be found again.
    dora = join("Dora", "sea")
    assert_equal ["Rusty old sword"], dora.last("room")[:items]
    switch(dora, "Dora", "hill")
    assert_equal ["Shiny sword", "Stick"], dora.last("room")[:items].sort
  end

  # Made by the last version with a single world, see the comment in the file.
  def test_a_saved_state_from_before_several_worlds
    old = YAML.safe_load_file(File.expand_path("state_version_2.yaml", __dir__))
    [[SEA], [SEA, HILL], [HILL, SEA]].each do |worlds|
      start(*worlds)
      @lobby.restore(old, 0)
      anna = log_in("Anna")
      assert_equal({ "sea" => "North beach" }, anna.last("menu")[:characters].first[:places])
      play(anna, "Anna")
      assert_equal "North beach", anna.last("room")[:name]
      assert_includes carried(anna), "Rusty old sword"
      assert_match(/^#1 .*Anna, account Anna\)\n    too sandy$/, admin("bugs"))
      assert_match(/Newbie: never entered/, admin("accounts"))
      assert_equal "sea", @lobby.state["bugs"].first["world"]
      restart(*worlds)
      play(anna = log_in("Anna"), "Anna")
      assert_includes carried(anna), "Rusty old sword"
    end
    start(HILL)
    assert_raises(RuntimeError) { @lobby.restore(old, 0) }
  end
end
