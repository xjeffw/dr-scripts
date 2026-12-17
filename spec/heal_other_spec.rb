# frozen_string_literal: true

require 'ostruct'

require_relative 'spec_helper'

# HealOther#initialize takes the wounds and runs healme, so the methods are
# exercised on a bare-allocated instance (HealOther.allocate) with the shared
# harness answering DRC/DRCH/DRStats; examples override replies with allow(...).
load_lic_class('heal-other.lic', 'HealOther')

RSpec.describe HealOther do
  # The fields of a DRCH::Wound that heal-other reads.
  WoundDouble = Struct.new(:body_part, :severity, :internal, :scar) do
    def internal?
      internal
    end

    def scar?
      scar
    end
  end unless defined?(WoundDouble)

  def wound(part, severity, internal: false, scar: false)
    WoundDouble.new(part, severity, internal, scar)
  end

  def build(take_scars: false)
    healer = HealOther.allocate
    healer.instance_variable_set(:@patient, 'Xaniste')
    healer.instance_variable_set(:@take_scars, take_scars)
    healer.instance_variable_set(:@events, [])
    healer
  end

  before do
    allow(DRStats).to receive(:health).and_return(100)
  end

  describe '#heal_scars_known?' do
    it 'is true with HS in empath_healing' do
      settings = OpenStruct.new(waggle_sets: {}, empath_healing: { 'HW' => [1], 'hs' => [1] })
      expect(build.heal_scars_known?(settings)).to be true
    end

    it "is true with Heal Scars in the 'healing' waggle set" do
      settings = OpenStruct.new(waggle_sets: { 'healing' => { 'Heal Scars' => {} } }, empath_healing: nil)
      expect(build.heal_scars_known?(settings)).to be true
    end

    it 'is false with Heal Wounds only' do
      settings = OpenStruct.new(waggle_sets: {}, empath_healing: { 'HW' => [1] })
      expect(build.heal_scars_known?(settings)).to be false
    end
  end

  describe '#select_wounds' do
    it 'takes fresh wounds, most severe first, and leaves scars without Heal Scars' do
      theirs = [
        wound('chest', 1),
        wound('right arm', 2, scar: true),
        wound('left leg', 2, internal: true)
      ]

      taken = build.select_wounds(theirs, [])

      expect(taken.map(&:body_part)).to eq(['left leg', 'chest'])
    end

    it 'takes scars too when it may' do
      theirs = [wound('right arm', 2, scar: true)]

      expect(build(take_scars: true).select_wounds(theirs, []).size).to eq(1)
    end

    it 'leaves a wound that with your own of the same kind would pass MAX_SEVERITY' do
      theirs = [wound('chest', 5), wound('chest', 5, internal: true)]
      mine = [wound('chest', 3)]

      taken = build.select_wounds(theirs, mine)

      expect(taken).to eq([wound('chest', 5, internal: true)])
    end

    it 'takes a wound that with your own reaches MAX_SEVERITY exactly' do
      theirs = [wound('chest', 4)]
      mine = [wound('chest', 3)]

      expect(build.select_wounds(theirs, mine).size).to eq(1)
    end
  end

  describe '#transfer_command' do
    it 'names only the body part for an external fresh wound' do
      expect(build.transfer_command(wound('left eye', 2))).to eq('transfer Xaniste left eye')
    end

    it 'adds INTERNAL and SCAR' do
      expect(build.transfer_command(wound('back', 2, internal: true, scar: true))).to eq('transfer Xaniste back internal scar')
    end
  end

  describe '#take_wounds' do
    it 'returns the keys of the transfers that started' do
      healer = build
      allow(DRC).to receive(:bput).and_return(
        'You feel the transfer beginning as a cold stillness settles in the center of your being',
        'Xaniste is not wounded in that location.'
      )

      pending = healer.take_wounds([wound('chest', 2), wound('back', 1, internal: true)])

      expect(pending).to eq(['chest|external|wound'])
    end

    it 'counts a transfer already running for that body part' do
      healer = build
      allow(DRC).to receive(:bput).and_return('You are already have an active transfer with Xaniste for that body part.')

      expect(healer.take_wounds([wound('chest', 2)])).to eq(['chest|external|wound'])
    end

    it 'touches again and retries once when the link has lapsed' do
      healer = build
      allow(DRC).to receive(:bput).and_return('You have no empathic link with Xaniste.', 'You feel the transfer beginning')
      allow(DRCH).to receive(:perceive_health_other).and_return({ 'wounds' => {} })

      expect(healer.take_wounds([wound('chest', 2)])).to eq(['chest|external|wound'])
      expect(DRCH).to have_received(:perceive_health_other).with('Xaniste').once
    end

    it 'takes no more once your vitality is low' do
      healer = build
      allow(DRStats).to receive(:health).and_return(HealOther::MIN_VITALITY - 1)
      allow(DRC).to receive(:bput)

      expect(healer.take_wounds([wound('chest', 2)])).to eq([])
      expect(DRC).not_to have_received(:bput)
    end
  end

  describe '#record_progress' do
    it "records the patient's healed and improving body parts" do
      healer = build
      healer.record_progress("You sense that Xaniste's external chest wounds are fully healed.")
      healer.record_progress("You sense that Xaniste's internal right leg wounds are better.")
      healer.record_progress("You sense that Xaniste's external left arm scars are fully healed.")

      expect(healer.instance_variable_get(:@events)).to eq(
        [
          ['chest|external|wound', true],
          ['right leg|internal|wound', false],
          ['left arm|external|scar', true]
        ]
      )
    end

    it "ignores another patient's transfers and other players' speech" do
      healer = build
      healer.record_progress("You sense that Rakava's external chest wounds are fully healed.")
      healer.record_progress(%(Bob says, "You sense that Xaniste's external chest wounds are fully healed."))

      expect(healer.instance_variable_get(:@events)).to be_empty
    end
  end

  describe '#wait_for_transfers' do
    it 'returns once every transfer is fully healed' do
      healer = build
      events = healer.instance_variable_get(:@events)
      allow(healer).to receive(:pause) do
        events << ['chest|external|wound', false] << ['chest|external|wound', true] << ['back|internal|wound', true]
      end

      healer.wait_for_transfers(['chest|external|wound', 'back|internal|wound'])

      expect(healer).to have_received(:pause).once
    end

    it 'gives up after IDLE_SECONDS without progress' do
      healer = build
      start = Time.now
      allow(Time).to receive(:now).and_return(start, start + HealOther::IDLE_SECONDS)
      allow(healer).to receive(:pause)

      healer.wait_for_transfers(['chest|external|wound'])

      expect(healer).to have_received(:pause).once
    end
  end
end
