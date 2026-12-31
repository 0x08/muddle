# For locations and characters that look different to players who have done
# something, see Effect.
module Reactive
  # Key of what somebody did or carries => description.
  attr_reader :description_after

  def description_for(player)
    after(description_after, player) || description
  end

  private

  # The last one that applies counts.
  def after(reactions, player)
    reactions.select { |key, _| player.meets?(key) }.values.last
  end
end
