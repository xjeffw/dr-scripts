# frozen_string_literal: true

require 'ostruct'

require_relative 'spec_helper'

load_lic_class('magic-training.lic', 'MagicTraining')

RSpec.describe MagicTraining do
  # Spells as base-spells enriches them: a planet spell (it has stats), a moon
  # spell, and an ordinary one. In Lich only the moon lookup returns nil on
  # failure (no moon up); a failed planet lookup still returns a truthy value.
  let(:spheres) { { 'abbrev' => 'IOTS', 'skill' => 'Augmentation', 'ritual' => true, 'stats' => %w[Discipline Agility Wisdom] } }
  let(:moonbeam) { { 'abbrev' => 'FM', 'skill' => 'Utility', 'mana' => 1, 'moon' => true } }
  let(:shield) { { 'abbrev' => 'MAF', 'skill' => 'Warding', 'mana' => 5 } }
  let(:settings) do
    OpenStruct.new(
      magic_training_room: 1234,
      magic_exp_training_max_threshold: 32,
      training_spells: { 'Augmentation' => spheres, 'Utility' => moonbeam, 'Warding' => shield },
      telescope_name: 'telescope',
      telescope_storage: { 'container' => 'backpack' }
    )
  end

  # Instantiate without running initialize, which parses args and loops until done.
  let(:magic_training) do
    instance = MagicTraining.allocate
    allow(instance).to receive(:check_health)
    instance
  end

  before do
    $test_settings = settings
    allow(DRCA).to receive(:cast_spells)
  end

  describe '#train_magics?' do
    it 'passes settings to the astral lookup' do
      expect(DRCMM).to receive(:update_astral_data).with(moonbeam, settings).and_return(moonbeam)
      expect(DRCMM).to receive(:update_astral_data).with(shield, settings).and_return(shield)

      expect(magic_training.train_magics?(%w[Utility Warding])).to be(true)
    end

    # DRCA.cast_spell finds the planet itself before casting, so a lookup here
    # would only sweep the telescope a second time.
    it 'leaves the planet lookup to the cast and casts a planet spell' do
      allow(DRCMM).to receive(:update_astral_data) { |data, _settings| data }

      expect(magic_training.train_magics?(%w[Augmentation])).to be(true)

      expect(DRCMM).not_to have_received(:update_astral_data).with(spheres, anything)
      expect(DRCA).to have_received(:cast_spells).with({ spell_name: spheres }, settings, anything)
    end

    it 'casts a moon spell while a moon is up' do
      allow(DRCMM).to receive(:update_astral_data) { |data, _settings| data }

      magic_training.train_magics?(%w[Utility])

      expect(DRCA).to have_received(:cast_spells).with({ spell_name: moonbeam }, settings, anything)
    end

    it 'skips a moon spell while no moon is up, and still casts the others' do
      allow(DRCMM).to receive(:update_astral_data) { |data, _settings| data == moonbeam ? nil : data }

      expect(magic_training.train_magics?(%w[Utility Warding])).to be(true)

      expect(DRCA).to have_received(:cast_spells).once
      expect(DRCA).to have_received(:cast_spells).with({ spell_name: shield }, settings, anything)
    end

    it 'reports nothing left to train when the only spell is a moon spell and no moon is up' do
      allow(DRCMM).to receive(:update_astral_data).and_return(nil)

      expect(magic_training.train_magics?(%w[Utility])).to be(false)
      expect(DRCA).not_to have_received(:cast_spells)
    end

    it 'does no astral lookup for a skill already over the learning threshold' do
      DRSkill._set_xp('Utility', 33)
      allow(DRCMM).to receive(:update_astral_data) { |data, _settings| data }

      magic_training.train_magics?(%w[Utility Warding])

      expect(DRCMM).not_to have_received(:update_astral_data).with(moonbeam, anything)
      expect(DRCMM).to have_received(:update_astral_data).with(shield, settings)
      expect(DRCA).to have_received(:cast_spells).once
    end

    it 'does no astral lookup for a skill not chosen to train' do
      allow(DRCMM).to receive(:update_astral_data) { |data, _settings| data }

      magic_training.train_magics?(%w[Warding])

      expect(DRCMM).not_to have_received(:update_astral_data).with(moonbeam, anything)
    end
  end

  describe '#train_magics? with use_auto_mana' do
    let(:items) { [{ 'name' => 'cambrinth ring', 'cap' => 5, 'stored' => false }] }
    let(:shield) { { 'abbrev' => 'MAF', 'skill' => 'Warding', 'mana' => 5, 'use_auto_mana' => true, 'auto_mana_cambrinth' => [2, 2] } }

    before do
      settings.cambrinth_items = items
      allow(DRCMM).to receive(:update_astral_data) { |data, _settings| data }
    end

    # As DRCA.check_discern does: it writes the discerned mana into the spell and,
    # with cambrinth_num_charges 0, empties cambrinth_items.
    def discern(mana, cambrinth = nil)
      allow(DRCA).to receive(:check_discern) do |data, given_settings|
        given_settings.cambrinth_items = []
        data['mana'] = mana
        data['cambrinth'] = cambrinth
        data
      end
    end

    def cast_spell
      cast = nil
      allow(DRCA).to receive(:cast_spells) { |spells, *_| cast = spells[:spell_name] }
      magic_training.train_magics?(%w[Warding])
      cast
    end

    it 'charges the listed cambrinth and preps the rest of the discerned mana' do
      discern(17)

      expect(cast_spell).to include('mana' => 13, 'cambrinth' => [2, 2])
      expect(settings.cambrinth_items).to eq(items)
    end

    # get_settings may hand back the same spell the next round, whose mana is
    # the minimum prep.
    it 'casts the same amounts every round and leaves the settings spell alone' do
      discern(17)
      original = shield.dup

      expect(Array.new(3) { cast_spell }).to all(include('mana' => 13, 'cambrinth' => [2, 2]))
      expect(shield).to eq(original)
    end

    it 'counts cambrinth the discern already put in towards the total' do
      discern(5, [[3, 3, 3, 3]])

      expect(cast_spell).to include('mana' => 13, 'cambrinth' => [2, 2])
    end

    it 'preps at the minimum when the total just covers it and the charges' do
      discern(9)

      expect(cast_spell).to include('mana' => 5, 'cambrinth' => [2, 2])
    end

    it 'casts as discerned while the total is too small for the charges' do
      discern(8)

      expect(cast_spell).to include('mana' => 8, 'cambrinth' => nil)
    end

    it 'casts as discerned when the spell lists no charges of its own' do
      shield.delete('auto_mana_cambrinth')
      discern(4, [[4, 4, 4, 4]])

      expect(cast_spell).to include('mana' => 4, 'cambrinth' => [[4, 4, 4, 4]])
    end

    it 'ignores the listed charges without use_auto_mana' do
      shield['use_auto_mana'] = false
      expect(DRCA).not_to receive(:check_discern)

      expect(cast_spell).to eq(shield)
    end
  end

  describe '#check_health' do
    let(:trainer) { MagicTraining.allocate }
    let(:healthy) { { 'score' => 0, 'bleeders' => [], 'poisoned' => false, 'diseased' => false } }

    before do
      DRStats.health = 100
      allow(DRC).to receive(:message)
      allow(DRC).to receive(:wait_for_script_to_complete)
    end

    # safe-room heals only a score above saferoom_health_threshold, so 0 there
    # means "heal any wound". An unwounded caster (score 0) keeps training.
    it 'keeps training at a wound score equal to saferoom_health_threshold' do
      allow(DRCH).to receive(:check_health).and_return(healthy)

      expect { trainer.check_health(50, 0) }.not_to raise_error
      expect(DRC).not_to have_received(:wait_for_script_to_complete)
    end

    it 'goes to safe-room and stops at a wound score above saferoom_health_threshold' do
      allow(DRCH).to receive(:check_health).and_return(healthy.merge('score' => 1))

      expect { trainer.check_health(50, 0) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:wait_for_script_to_complete).with('safe-room', ['force'])
    end
  end
end
