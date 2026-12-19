# frozen_string_literal: true

require 'ostruct'
require_relative 'spec_helper'

# Test suite for checkfavors.lic. CheckFavors#initialize reads the settings and
# checks the favors at once, so the specs drive #check_favors on bare-allocated
# instances (load_lic_class, spec_helper.rb).
load_lic_class('checkfavors.lic', 'CheckFavors')

RSpec.describe CheckFavors do
  let(:check) do
    CheckFavors.allocate.tap do |favors|
      favors.instance_variable_set(:@settings, OpenStruct.new(favor_goal: 5, favor_god: 'Hodierna'))
      favors.instance_variable_set(:@hometown, { 'favor_altar' => { 'id' => 5865 } })
    end
  end
  let(:sent) { [] }

  # Answers DRC.bput by the command's start. As lich-5's bput does, only the text
  # the first matching pattern matches comes back, and '' (its timeout) when none
  # matches, so the specs cover the patterns each call passes.
  def game(replies)
    allow(DRC).to receive(:bput) do |command, *patterns|
      sent << command
      key = replies.keys.find { |prefix| command.start_with?(prefix) }
      raise "unexpected bput command in test: #{command.inspect}" unless key

      line = replies[key]
      patterns.flatten.lazy.map { |pattern| line[pattern.is_a?(Regexp) ? pattern : /#{pattern}/i] }.find(&:itself).to_s
    end
  end

  before do
    allow(check).to receive(:run_favors)
    allow(check).to receive(:fput)
  end

  describe '#check_favors' do
    it 'gets an orb when there is none' do
      game('favor'               => 'You currently have 2 favors.',
           'tap my Hodierna orb' => 'I could not find what you were referring to.')
      check.check_favors
      expect(check).to have_received(:run_favors)
      expect(check).to have_received(:fput).with('stow my orb')
    end

    # TAP MY <god> ORB with no orb for a character whose name starts with "My"
    # (Mystilai): the game taps the character instead.
    it 'gets an orb when TAP MY taps the character itself' do
      game('favor'               => 'You currently have 2 favors.',
           'tap my Hodierna orb' => 'You tap yourself on the chest.')
      check.check_favors
      expect(check).to have_received(:run_favors)
      expect(sent).not_to include(a_string_starting_with('rub'))
    end

    it 'rubs the orb it has instead of getting another' do
      game('favor'               => 'You currently have 2 favors.',
           'tap my Hodierna orb' => 'The orb is delicate and should be handled with care.',
           'rub my Hodierna orb' => 'The orb is not yet fully prepared.')
      check.check_favors
      expect(check).not_to have_received(:run_favors)
      expect(sent).to include('rub my Hodierna orb')
    end

    it 'does nothing at the favor goal' do
      game('favor' => 'You currently have 5 favors.')
      check.check_favors
      expect(sent).to eq(['favor'])
    end
  end
end
