require "minitest/autorun"
require_relative "../lib/muddle/password"

class PasswordTest < Minitest::Test
  def test_create_and_match
    stored = Password.create("correct horse é")
    refute_includes stored, "horse"
    assert Password.matches?("correct horse é", stored)
    refute Password.matches?("Correct horse é", stored)
    refute Password.matches?("", stored)
    refute_equal stored, Password.create("correct horse é"), "the salt must differ"
  end
end
