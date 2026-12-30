require "minitest/autorun"
require "logger"
require "yaml"
require_relative "../lib/muddle/configuration"
require_relative "../lib/muddle/lobby"
require_relative "../lib/muddle/muddle_engine"

class LobbyTest < Minitest::Test
  class FakeClient
    attr_reader :events, :address

    def initialize(address = nil)
      @address = address
      @events = []
      @closed = false
    end

    def deliver(event) = @events.push(event)
    def close = @closed = true
    def closed? = @closed
    def last(type) = @events.reverse.find { |e| e[:type] == type }
    def error = @events.last[:type] == "error" ? @events.last[:code] : nil
    def texts = @events.filter_map { |e| e[:text] }
    def menu = last("menu")[:characters].map { |c| c[:name] }
  end

  # The real thing is slow on purpose.
  module FastPasswords
    def self.create(password) = "hash of #{password.sum}"
    def self.matches?(password, stored) = create(password) == stored
  end

  WORLD = {
    "items" => { "rusty_sword" => { "name" => "Rusty old sword", "type" => "weapon", "damage" => 1 } },
    "locations" => {
      "beach" => { "name" => "The beach", "to" => ["north_beach"], "items" => ["rusty_sword"] },
      "north_beach" => { "name" => "North beach", "to" => ["beach"] },
    },
    "npcs" => { "parrot" => { "name" => "Parrot", "hitpoints" => 1, "location" => "north_beach" } },
  }.freeze
  PASSWORD = "long enough".freeze

  def setup
    start(WORLD)
  end

  def start(world, **options)
    logger = Logger.new(nil)
    @configuration = Configuration.new(logger: logger)
    @configuration.parse_dict(world)
    @lobby = Lobby.new(MuddleEngine.new(@configuration, logger: logger, **options), passwords: FastPasswords, logger: logger)
  end

  def send_message(client, type, now: 0, **fields)
    @lobby.receive(client, { "type" => type, **fields.transform_keys(&:to_s) }, now)
    client
  end

  def register(account, password = PASSWORD) = send_message(FakeClient.new, "register", account: account, password: password)
  def log_in(account, password = PASSWORD, now: 0) = send_message(FakeClient.new, "login", account: account, password: password, now: now)
  def resume(old, now: 0) = send_message(FakeClient.new, "resume", token: old.last("welcome")[:token], now: now)
  def command(client, text) = send_message(client, "command", text: text)

  def join(name)
    client = register(name)
    send_message(client, "create", name: name)
    send_message(client, "play", name: name)
  end

  def test_register_and_log_in
    anna = register("Anna")
    assert_empty anna.menu
    send_message(anna, "create", name: "Pirate")
    assert_equal ["Pirate"], log_in("anna").menu
    assert_equal "login_failed", log_in("Anna", "something else").error
    assert_equal "login_failed", log_in("Nobody").error
  end

  def test_registration_refusals
    register("Anna")
    assert_equal "name_taken", register("ANNA").error
    ["x", "a b", "<b>", "", nil, 5, ["a"], "\xff"].each { |n| assert_equal "invalid_name", register(n).error, n.inspect }
    ["short", "x" * 201, nil, 12345678, "\xff" * 9].each { |p| assert_equal "invalid_password", register("Bob", p).error, p.inspect }
  end

  def test_nothing_works_without_logging_in
    [["create", { name: "Eve" }], ["play", { name: "Eve" }], ["command", { text: "look" }], ["rename", {}], ["logout", {}], [nil, {}]].each do |type, fields|
      assert_empty send_message(FakeClient.new, type, **fields).events
    end
    assert_equal "unknown_session", send_message(FakeClient.new, "resume").error
    assert_equal "unknown_session", send_message(FakeClient.new, "resume", token: "guess").error
  end

  def test_logged_out_accounts_have_no_session
    anna = register("Anna")
    send_message(anna, "logout")
    assert anna.closed?
    assert_equal "unknown_session", send_message(FakeClient.new, "resume", token: nil).error
    assert_equal "unknown_session", resume(anna).error
  end

  def test_repeated_failures_lock_the_account_for_a_while
    anna = join("Anna")
    5.times { assert_equal "login_failed", log_in("Anna", "wrong guess").error }
    assert_equal "locked", log_in("Anna", now: 59).error
    refute resume(anna, now: 59).error # whoever is logged in isn't bothered
    refute log_in("Anna", now: 61).error
  end

  def test_character_limits
    anna = register("Anna")
    register("Bob").then { |bob| send_message(bob, "create", name: "Bobby") }
    ["bobby", "PARROT"].each { |n| assert_equal "name_taken", send_message(anna, "create", name: n).error }
    ["x", nil, "a b"].each { |n| assert_equal "invalid_name", send_message(anna, "create", name: n).error }
    %w[One1 Two2 Three3 Four4 Five5].each { |n| refute send_message(anna, "create", name: n).error }
    assert anna.last("menu")[:full]
    assert_equal "too_many_characters", send_message(anna, "create", name: "Six6").error
  end

  def test_nobody_can_use_the_characters_of_somebody_else
    join("Bob")
    anna = register("Anna")
    count = anna.events.size
    send_message(anna, "play", name: "Bob")
    send_message(anna, "rename", name: "Bob", to: "Bert")
    assert_equal count, anna.events.size
  end

  def test_rename
    bob = join("Bob")
    anna = join("Anna")
    command(anna, "quit")
    send_message(anna, "rename", name: "Anna", to: "anna") # only the capitals
    assert_equal ["anna"], anna.menu
    assert_equal "name_taken", send_message(anna, "rename", name: "anna", to: "bob").error
    send_message(anna, "rename", name: "anna", to: "Carol")
    send_message(anna, "play", name: "Carol")
    command(bob, "who")
    assert_equal "Playing now: Bob, Carol.", bob.texts.last
    refute log_in("Anna").error # the account keeps its name
  end

  def test_only_one_character_at_a_time
    bob = join("Bob")
    anna = join("Anna")
    command(anna, "quit")
    send_message(anna, "create", name: "Pirate")
    send_message(anna, "play", name: "Anna")
    send_message(anna, "play", name: "Pirate") # not possible while playing
    command(bob, "who")
    assert_equal "Playing now: Anna, Bob.", bob.texts.last

    elsewhere = log_in("Anna")
    assert anna.closed?
    @lobby.disconnect(anna, 0)
    send_message(elsewhere, "play", name: "Pirate")
    assert_includes bob.texts, "Anna fades away."
    command(bob, "who")
    assert_equal "Playing now: Bob, Pirate.", bob.texts.last
    @lobby.tick(500)
    command(elsewhere, "look")
    assert_equal ["Bob"], elsewhere.last("room")[:characters]
  end

  def test_reconnecting_continues_the_game
    bob = join("Bob")
    anna = join("Anna")
    command(anna, "get sword")
    [30, 5000].each do |away| # still in the world, and long gone from it
      @lobby.disconnect(anna, 0)
      @lobby.tick(away)
      anna = resume(anna, now: away)
      command(anna, "i")
      assert_equal "You are carrying:\n• Rusty old sword (in use)", anna.texts.last
    end
    assert_equal 1, bob.texts.count("Anna fades away.")
  end

  def test_sessions_expire
    anna = join("Anna")
    @lobby.disconnect(anna, 0)
    @lobby.tick(Lobby::SESSION_SECONDS + 1)
    assert_equal "unknown_session", resume(anna).error
    refute log_in("Anna").error
  end

  def test_full_world
    start(WORLD, max_players: 1)
    anna = join("Anna")
    bob = join("Bob")
    assert_equal "full", bob.events[-2][:code]
    command(anna, "quit")
    send_message(bob, "play", name: "Bob")
    assert bob.last("room")
  end

  def test_background_work
    jobs = []
    @lobby.background = ->(work, &done) { jobs << -> { done.call(work&.call) } }
    first = register("Anna")
    second = register("Anna")
    send_message(first, "register", account: "Again", password: PASSWORD) # ignored while waiting
    assert_equal 2, jobs.size
    jobs.shift(2).each(&:call)
    assert first.last("menu")
    assert_equal "name_taken", second.error

    gone = log_in("Anna")
    @lobby.disconnect(gone, 0)
    gone.close
    jobs.shift.call
    assert_nil gone.last("welcome")
    refute first.closed?

    @lobby.background = ->(_work, &done) { done.call(nil) }
    assert_equal "busy", log_in("Anna").error
  end

  # As a real restart: by way of YAML, into newly configured objects.
  def restart(world = WORLD, now: 1000)
    state = YAML.safe_load(YAML.dump(@lobby.state))
    start(world)
    @lobby.restore(state, now)
    state
  end

  def test_restart
    anna = join("Null") # a name that YAML could misread
    command(anna, "get sword")
    command(anna, "go north")
    bob = join("Bob")
    command(bob, "quit")
    before = restart
    assert_equal before, @lobby.state
    refute_includes YAML.dump(before), anna.last("welcome")[:token]

    anna = resume(anna, now: 1001)
    assert_equal "North beach", anna.last("room")[:name]
    command(anna, "i")
    assert_equal "You are carrying:\n• Rusty old sword (in use)", anna.texts.last
    command(anna, "who")
    assert_equal "Playing now: Null.", anna.texts.last
    assert_equal ["Bob"], resume(bob, now: 1001).menu
    refute log_in("null").error
  end

  def test_restart_with_a_changed_world
    anna = join("Anna")
    command(anna, "get sword")
    command(anna, "go north")
    world = Marshal.load(Marshal.dump(WORLD))
    world["items"]["lamp"] = { "name" => "Lamp", "type" => "weapon", "damage" => 0 }
    world["locations"] = { "beach" => { "name" => "The beach", "items" => ["lamp", "rusty_sword", "rusty_sword"] } }
    world["npcs"]["parrot"]["location"] = "beach"
    restart(world)
    anna = resume(anna, now: 1001)
    assert_equal "The beach", anna.last("room")[:name]
    assert_equal ["Lamp", "Rusty old sword"], anna.last("room")[:items]
    command(anna, "i")
    assert_equal "You are carrying:\n• Rusty old sword (in use)", anna.texts.last
  end

  def test_restoring_older_or_trimmed_files
    @lobby.restore({ "players" => { "abc" => { "name" => "Anna", "location" => "beach" } },
                     "npcs" => {}, "items" => { "beach/rusty_sword/1" => { "player" => "abc" } } }, 0)
    refute join("Anna").error
    @lobby.restore({}, 0)
    assert_equal ["rusty_sword"], @configuration.locations["beach"].items.map(&:id)
  end

  def change_password(client, current, new, now: 0) = send_message(client, "password", now: now, current: current, new: new)

  def test_change_password
    anna = register("Anna")
    @lobby.accounts_changed?
    assert_equal "wrong_password", change_password(anna, "wrong guess", "brand new one").error
    ["short", nil, "x" * 201].each { |p| assert_equal "invalid_password", change_password(anna, PASSWORD, p).error }
    refute @lobby.accounts_changed?
    assert change_password(anna, PASSWORD, "brand new one").last("password_changed")
    assert @lobby.accounts_changed?
    refute anna.closed?
    restart
    assert_equal "login_failed", log_in("Anna").error
    refute log_in("Anna", "brand new one").error
  end

  def test_guessing_the_current_password_locks_the_account_too
    anna = register("Anna")
    5.times { change_password(anna, "wrong guess", "brand new one") }
    assert_equal "locked", change_password(anna, PASSWORD, "brand new one").error
    refute change_password(anna, PASSWORD, "brand new one", now: 61).error
  end

  def test_restart_with_copies_of_items
    world = Marshal.load(Marshal.dump(WORLD))
    world["items"]["rusty_sword"]["respawn"] = 100
    anna = join("Anna")
    command(anna, "get sword")
    restart(world) # it was unique until now
    anna = resume(anna, now: 1000)
    [1000, 1100].each { |now| @lobby.tick(now) }
    command(anna, "get sword")
    command(anna, "go north")
    command(anna, "drop sword")
    before = restart(world)
    assert_equal 2, before["worlds"]["world"]["items"].size
    anna = resume(anna, now: 1000)
    assert_equal ["Rusty old sword"], anna.last("room")[:items]
    command(anna, "i")
    assert_equal "You are carrying:\n• Rusty old sword (in use)", anna.texts.last
    assert_equal ["rusty_sword"], @configuration.locations["beach"].items.map(&:id)

    restart # unique again: nobody loses anything
    command(anna = resume(anna, now: 1000), "i")
    assert_equal "You are carrying:\n• Rusty old sword (in use)", anna.texts.last
  end

  def test_health_survives_a_restart
    anna = join("Anna")
    state = YAML.safe_load(YAML.dump(@lobby.state))
    state["accounts"]["Anna"]["characters"].each_value { |c| c["worlds"]["world"]["hitpoints"] = 7 }
    start(WORLD)
    @lobby.restore(state, 0)
    command(anna = resume(anna), "health")
    assert_equal "Your health is 7 of 20.", anna.texts.last
  end

  def test_hint_until_players_get_going
    world = Marshal.load(Marshal.dump(WORLD)).merge("hint" => "Try this.")
    world["locations"]["beach"]["note"] = "A beach."
    world["items"]["rusty_sword"]["note"] = "A sword."
    start(world)
    anna = join("Anna")
    assert_equal "Try this.", anna.texts.last
    again = ->(client) { command(client, "quit"); client.events.clear; send_message(client, "play", name: "Anna").texts }
    anna = resume(anna) # only lost the connection
    refute_includes anna.texts, "Try this."
    assert_includes again.(anna), "Try this."
    command(anna, "get sword")
    refute_includes again.(anna), "Try this."
  end

  def test_hint_without_notes_is_for_newcomers
    start(WORLD.merge("hint" => "Try this."))
    anna = join("Anna")
    assert_equal "Try this.", anna.texts.last
    command(anna, "quit")
    anna.events.clear
    refute_includes send_message(anna, "play", name: "Anna").texts, "Try this."
  end

  def test_the_story_is_told_once
    start(WORLD.merge("story" => "Once upon a time."))
    anna = register("Anna")
    send_message(anna, "create", name: "Anna")
    restart(WORLD.merge("story" => "Once upon a time."))
    anna = resume(anna)
    2.times do
      send_message(anna, "play", name: "Anna")
      command(anna, "quit")
    end
    assert_equal 1, anna.texts.count("Once upon a time.")
    send_message(anna, "play", name: "Anna")
    command(anna, "story")
    assert_equal 2, anna.texts.count("Once upon a time.")
  end

  def test_discoveries_survive_a_restart
    world = Marshal.load(Marshal.dump(WORLD))
    world["locations"]["beach"]["uses"] = { "rusty_sword" => { "text" => "Swoosh.", "once" => true, "title" => "the brave", "note" => "Swooshed!" } }
    start(world)
    anna = join("Anna")
    command(anna, "get sword")
    command(anna, "use sword")
    before = restart(world)
    assert_equal before, @lobby.state
    anna = resume(anna, now: 1000)
    command(anna, "who")
    assert_equal "Playing now: Anna (the brave).", anna.texts.last
    command(anna, "journal")
    assert_equal "In your journal:\n• Swooshed!", anna.texts.last
    command(anna, "use sword")
    assert_equal "You have already done that.", anna.texts.last
  end

  Clock = Struct.new(:now)

  def test_statistics
    logger = Logger.new(nil)
    clock = Clock.new(Time.at(1_000_000_000))
    engine = MuddleEngine.new(@configuration, logger: logger)
    @lobby = Lobby.new(engine, passwords: FastPasswords, clock: clock, logger: logger)
    day = 24 * 60 * 60
    register("Lurker") # never played
    anna = join("Anna")
    bob = join("Bob")
    assert_equal({ online: 2, recent: 2 }, @lobby.statistics)
    command(bob, "quit") # still connected, but not playing
    send_message(bob, "create", name: "Bobby")
    assert_equal({ online: 1, recent: 2 }, @lobby.statistics)

    clock.now += 6 * day
    @lobby.tick(0)
    @lobby.disconnect(anna, 0)
    assert_equal({ online: 0, recent: 2 }, @lobby.statistics)
    clock.now += 2 * day
    assert_equal({ online: 0, recent: 1 }, @lobby.statistics) # Anna was here 2 days ago

    state = YAML.safe_load(YAML.dump(@lobby.state))
    @lobby = Lobby.new(engine, passwords: FastPasswords, clock: clock, logger: logger)
    @lobby.restore(state, 0)
    assert_equal({ online: 0, recent: 1 }, @lobby.statistics)
    clock.now += 5 * day
    assert_equal({ online: 0, recent: 0 }, @lobby.statistics)
  end

  def test_limit_on_new_accounts
    from = ->(address, name, now) { send_message(FakeClient.new(address), "register", account: name, password: PASSWORD, now: now) }
    5.times { |i| assert_nil from.("1.1.1.1", "Anna#{i}", 0).error }
    assert_equal "name_taken", from.("1.1.1.1", "Anna0", 0).error
    assert_equal "too_many_accounts", from.("1.1.1.1", "Eve", 86_399).error
    assert_nil from.("2.2.2.2", "Bob", 86_399).error
    assert_nil from.("1.1.1.1", "Eve", 86_400).error
    assert_empty log_in("Anna0").menu
  end

  def test_limit_holds_for_simultaneous_registrations
    jobs = []
    @lobby.background = ->(work, &done) { jobs << -> { done.call(work.call) } }
    clients = 8.times.map { |i| send_message(FakeClient.new("1.1.1.1"), "register", account: "Anna#{i}", password: PASSWORD) }
    jobs.each(&:call)
    assert_equal [nil] * 5 + ["too_many_accounts"] * 3, clients.map(&:error)
  end

  def test_maximum_number_of_accounts
    engine = MuddleEngine.new(@configuration, logger: Logger.new(nil))
    @lobby = Lobby.new(engine, passwords: FastPasswords, max_accounts: 1, logger: Logger.new(nil))
    assert_nil register("Anna").error
    assert_equal "no_new_accounts", register("Bob").error
    assert_empty log_in("Anna").menu
  end

  def admin(action, argument = nil)
    result = nil
    @lobby.administer({ "action" => action, "argument" => argument }, 0) { |r| result = r }
    result
  end

  def test_reset_password
    anna = join("Anna")
    5.times { log_in("Anna", "wrong password") }
    assert_equal "locked", log_in("Anna").error
    @lobby.accounts_changed?
    password = admin("reset-password", "anna")[:text][/password of Anna is: (\w{12})$/, 1]
    assert @lobby.accounts_changed?
    assert anna.closed?
    assert_equal "unknown_session", resume(anna).error
    assert_equal "login_failed", log_in("Anna").error
    assert_equal ["Anna"], log_in("Anna", password).menu
  end

  def test_admin_mistakes
    join("Anna")
    %w[reset-password block unblock delete].product([nil, "Nobody", 5]).each do |action, name|
      assert_equal({ error: "There is no account with that name." }, admin(action, name))
    end
    assert_equal({ error: "Anna isn't blocked." }, admin("unblock", "Anna"))
    assert_equal({ error: "There is no bug with that number." }, admin("close-bug", "1"))
    assert_equal({ error: "Unknown action." }, admin("explode"))
  end

  def test_block
    anna = join("Anna")
    bob = join("Bob")
    admin("block", "anna")
    assert anna.closed?
    assert_includes bob.texts, "Anna fades away."
    assert_equal "blocked", log_in("Anna").error
    assert_equal "login_failed", log_in("Anna", "wrong password").error # strangers don't need to know
    assert_equal "unknown_session", resume(anna).error
    restart
    assert_equal "blocked", log_in("Anna").error
    assert_match(/^Anna \[blocked\] \(last played/, admin("accounts")[:text])
    admin("unblock", "Anna")
    assert_equal ["Anna"], log_in("Anna").menu
  end

  def test_delete
    world = Marshal.load(Marshal.dump(WORLD)) # with a unique sword
    start(world)
    anna = join("Anna")
    command(anna, "get sword")
    assert_equal({ text: "Anna is deleted, with Anna." }, admin("delete", "Anna"))
    assert anna.closed?
    assert_equal "login_failed", log_in("Anna").error
    bob = join("Bob")
    assert_equal ["Rusty old sword"], bob.last("room")[:items]
    assert_equal "Bob", @lobby.state["accounts"].keys.join
    assert_empty register("Anna").menu
  end

  def test_blocked_or_deleted_while_logging_in
    %w[block delete].zip(%w[blocked login_failed]).each do |action, error|
      start(WORLD)
      register("Anna")
      jobs = []
      @lobby.background = ->(work, &done) { jobs << -> { done.call(work.call) } }
      client = log_in("Anna")
      admin(action, "Anna")
      jobs.each(&:call)
      assert_equal error, client.error
      assert_equal 0, @lobby.statistics[:online]
    end
  end

  def test_accounts
    assert_equal "There are no accounts yet.", admin("accounts")[:text]
    register("Lurker")
    join("Anna")
    bob = register("Bob")
    send_message(bob, "create", name: "Bobby")
    time = '\d{4}-\d\d-\d\d \d\d:\d\d UTC'
    text = admin("accounts")[:text]
    assert_match(/\AAnna \(playing now, created #{time}\)\n    Anna: in The beach; played 0 min$/, text)
    assert_match(/^Lurker \(never played, created #{time}\)\n    no characters$/, text)
    assert_match(/^Bob \(never played, created #{time}\)\n    Bobby: never entered the world$/, text)
  end

  def test_progress
    world = Marshal.load(Marshal.dump(WORLD))
    world["items"]["rusty_sword"]["note"] = "There is a sword."
    world["npcs"]["parrot"]["note"] = "There is a parrot."
    start(world)
    anna = join("Anna")
    command(anna, "get sword")
    command(anna, "go north")
    assert_match(/Anna: in North beach; journal 1 of 2;/, admin("accounts")[:text])
    @configuration.notes.clear
    assert_match(/Anna: in North beach; played/, admin("accounts")[:text])
  end

  def test_time_played
    anna = join("Anna")
    played = -> { admin("accounts")[:text][/; played (.*)$/, 1] }
    (0..200).step(10) { |now| @lobby.tick(now) }
    assert_equal "3 min", played.()
    # Whoever leaves the game open isn't playing.
    (210..5000).step(10) { |now| @lobby.tick(now) }
    assert_equal "4 min", played.()
    (5000..8600).step(100) do |now|
      send_message(anna, "command", text: "look", now: now)
      @lobby.tick(now)
    end
    assert_equal "1 h 4 min", played.()
    command(anna, "quit") # in the menu
    @lobby.tick(8700)
    assert_equal "1 h 4 min", played.()
    restart
    assert_equal "1 h 4 min", played.()
  end

  def test_accounts_from_before_time_was_kept
    join("Anna")
    state = @lobby.state
    account = state["accounts"]["Anna"]
    account.delete("created")
    account["characters"].each_value { |c| c["worlds"]["world"].delete("played") }
    start(WORLD)
    @lobby.restore(state, 0)
    assert_match(/\AAnna \(last played [^,]*\)\n    Anna: in The beach\z/, admin("accounts")[:text])
    anna = log_in("Anna")
    send_message(anna, "play", name: "Anna")
    [0, 100].each { |now| @lobby.tick(now) }
    assert_match(/in The beach; played at least 1 min\z/, admin("accounts")[:text])
  end

  def test_bugs
    assert_equal "Nobody has reported any bugs.", admin("bugs")[:text]
    anna = join("Anna")
    command(anna, "bug")
    assert_match(/What's wrong/, anna.texts.last)
    command(anna, "BUG the parrot  is rude\e[31m")
    assert_match(/Thank you/, anna.texts.last)
    command(join("Bob"), "bug more parrots")
    restart
    text = admin("bugs")[:text]
    assert_match(/\A#1 \d{4}-\d\d-\d\d \d\d:\d\d UTC, in beach \(Anna, account Anna\)\n    the parrot  is rude \[31m\n#2 .*Bob/, text)
    assert_equal({ text: "Closed #1: the parrot  is rude [31m" }, admin("close-bug", "#1"))
    refute_match(/#1 /, admin("bugs")[:text])
    admin("delete", "Bob")
    assert_match(/Bob, account deleted/, admin("bugs")[:text])
  end

  def test_too_many_bugs
    anna = join("Anna")
    6.times { |i| command(anna, "bug number #{i}") }
    assert_match(/Try again later/, anna.texts.last)
    assert_equal 5, admin("bugs")[:text].scan("number").size
  end

  def test_another_world_is_refused
    join("Anna")
    state = @lobby.state
    other = Marshal.load(Marshal.dump(WORLD))
    other["npcs"] = { "robot" => other["npcs"]["parrot"] }
    start(other)
    error = assert_raises(RuntimeError) { @lobby.restore(state, 0) }
    assert_match(/another world file.*parrot/, error.message)
  end
end
