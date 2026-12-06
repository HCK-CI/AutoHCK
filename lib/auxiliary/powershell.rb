# typed: true
# frozen_string_literal: true

module AutoHCK
  module PowerShell
    # PowerShell also recognizes typographic single quotes as delimiters.
    def self.string_literal(value)
      "'#{value.to_s.gsub(/['\u2018-\u201b]/) { |quote| quote * 2 }}'"
    end
  end
end
