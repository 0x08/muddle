# The part of the lobby for the administrator: see bin/muddle-admin.
module Administration
  # Does what the request, a hash, asks for. Calls the block with the answer:
  # a hash with :text, or :error if it didn't work.
  def administer(request, now, &answer)
    case request["action"]
    when "accounts" then answer.call(text: list_accounts)
    when "bugs" then answer.call(text: list_bugs)
    when "close-bug" then answer.call(close_bug(request["argument"]))
    when "reset-password", "block", "unblock", "delete"
      account = find_account(clean(request["argument"]))
      return answer.call(error: "There is no account with that name.") if account.nil?
      case request["action"]
      when "reset-password" then reset_password(account, now, &answer)
      when "block" then answer.call(block(account))
      when "unblock" then answer.call(unblock(account))
      when "delete" then answer.call(delete(account))
      end
    else
      answer.call(error: "Unknown action.")
    end
  end

  private

  def list_accounts
    return "There are no accounts yet." if @accounts.empty?
    @accounts.values.sort_by { |a| -(a.last_played || 0) }.map do |account|
      seen = if in_game?(account)
          "playing now"
        elsif account.last_played
          "last played #{format_time(account.last_played)}"
        else
          "never played"
        end
      seen += ", created #{format_time(account.created)}" if account.created
      characters = account.characters.flat_map { |character| describe(character, account).map { |line| "\n    #{line}" } }
      characters = ["\n    no characters"] if characters.empty?
      "#{account.name}#{" [blocked]" if account.blocked} (#{seen})#{characters.join}"
    end.join("\n")
  end

  # How far somebody got with a character, for every world it has been to.
  def describe(character, account)
    players = character.players.values.reject(&:newcomer)
    return ["#{character.name}: never entered #{@worlds.size > 1 ? "a" : "the"} world"] if players.empty?
    players.map { |player| describe_progress(player, account) }
  end

  def describe_progress(character, account)
    name = [character.name, character.title].compact.join(", ")
    found, total = character.world.journal_progress(character)
    facts = ["in #{character.location.name}"]
    facts.unshift(character.world.name) if @worlds.size > 1
    facts << "journal #{found} of #{total}" if total > 0
    # Time played wasn't kept from the start.
    if account.created
      facts << "played #{format_duration(character.played)}"
    elsif character.played > 0
      facts << "played at least #{format_duration(character.played)}"
    end
    "#{name}: #{facts.join("; ")}"
  end

  def list_bugs
    return "Nobody has reported any bugs." if @bugs.empty?
    @bugs.map do |bug|
      account = @accounts.each_value.find { |a| a.characters.any? { |c| c.id == bug["player"] } }
      from = account ? "#{bug["character"]}, account #{account.name}" : "#{bug["character"]}, account deleted"
      "##{bug["number"]} #{format_time(bug["time"])}, in #{"#{bug["world"]}/" if @worlds.size > 1}#{bug["location"]} (#{from})\n    #{bug["text"]}"
    end.join("\n")
  end

  def close_bug(number)
    number = number.to_s.delete_prefix("#").to_i
    bug = @bugs.find { |b| b["number"] == number }
    return { error: "There is no bug with that number." } if bug.nil?
    @bugs.delete(bug)
    @accounts_changed = true
    { text: "Closed ##{bug["number"]}: #{bug["text"]}" }
  end

  # For people who forgot their password.
  def reset_password(account, now)
    password = SecureRandom.alphanumeric(12)
    @background.call(-> { @passwords.create(password) }) do |hash|
      next yield(error: "The server is too busy. Try again in a moment.") if hash.nil?
      account.password_hash = hash
      account.failed_logins = 0
      account.locked_until = nil
      # Whoever was logged in may not be the owner.
      if (client = account.client)
        @clients.delete(client)
        detach(account, now)
        say_goodbye(client, "Your password was reset. Please log in again.")
      end
      account.session = nil
      @accounts_changed = true
      @logger.info("password of account #{account.name} reset")
      yield(text: "The new password of #{account.name} is: #{password}\n" \
                  "Ask them to change it: after logging in, with \"Change password\".")
    end
  end

  def block(account)
    return { error: "#{account.name} is already blocked." } if account.blocked
    account.blocked = true
    throw_out(account, "Your account is blocked.")
    @logger.info("account #{account.name} blocked")
    { text: "#{account.name} can't log in any more." }
  end

  def unblock(account)
    return { error: "#{account.name} isn't blocked." } unless account.blocked
    account.blocked = false
    @accounts_changed = true
    @logger.info("account #{account.name} unblocked")
    { text: "#{account.name} can log in again." }
  end

  def delete(account)
    throw_out(account, "Your account was deleted.")
    account.characters.each { |c| c.players.each_value { |player| player.world.forget(player) } }
    @accounts.delete(fold(account.name))
    @logger.info("account #{account.name} deleted")
    names = account.characters.map(&:name)
    { text: "#{account.name} is deleted#{", with #{names.join(", ")}" if names.any?}." }
  end

  # Out of the world at once, without the usual time to reconnect.
  def throw_out(account, text)
    client = account.client
    touch(account) if in_game?(account)
    leave_world(account)
    account.playing = account.client = account.session = nil
    @accounts_changed = true
    return if client.nil?
    @clients.delete(client)
    say_goodbye(client, text)
  end

  def format_duration(seconds)
    hours, minutes = (seconds / 60).floor.divmod(60)
    hours > 0 ? "#{hours} h #{minutes} min" : "#{minutes} min"
  end

  def format_time(seconds)
    Time.at(seconds).utc.strftime("%Y-%m-%d %H:%M UTC")
  end
end
