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

  # An instance in `wait` mode, waiting for Rakava and Xaniste.
  def build_waiting
    healer = build
    healer.instance_variable_set(:@patient, nil)
    healer.instance_variable_set(:@friends, %w[Rakava Xaniste])
    healer.instance_variable_set(:@queue, [])
    healer.instance_variable_set(:@asked, [])
    healer.instance_variable_set(:@present, [])
    healer.instance_variable_set(:@serving, nil)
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

  describe '#keep_alive' do
    around do |example|
      saved = $_LASTUPSTREAM_
      example.run
    ensure
      $_LASTUPSTREAM_ = saved
    end

    let(:start) { Time.now }
    let(:healer) { build_waiting.tap { |healer| allow(healer).to receive(:fput) } }

    # Calls keep_alive at each of the given seconds after start.
    def keep_alive_at(*seconds)
      seconds.each do |second|
        allow(Time).to receive(:now).and_return(start + second)
        healer.keep_alive
      end
    end

    it 'sends a look after KEEPALIVE_SECONDS without a command, then counts from it' do
      $_LASTUPSTREAM_ = '[healme]>health'
      keep_alive_at(0, HealOther::KEEPALIVE_SECONDS - 1)
      expect(healer).not_to have_received(:fput)

      keep_alive_at(HealOther::KEEPALIVE_SECONDS, HealOther::KEEPALIVE_SECONDS + 1)
      expect(healer).to have_received(:fput).with('look').once

      keep_alive_at(2 * HealOther::KEEPALIVE_SECONDS)
      expect(healer).to have_received(:fput).with('look').twice
    end

    it "counts another script's command as activity, even a repeated one" do
      $_LASTUPSTREAM_ = +'[go2]>look'
      keep_alive_at(0)
      $_LASTUPSTREAM_ = +'[go2]>look'
      keep_alive_at(HealOther::KEEPALIVE_SECONDS - 1, HealOther::KEEPALIVE_SECONDS + 1)

      expect(healer).not_to have_received(:fput)
    end

    it "answers the game's idle warning at once, and only once" do
      keep_alive_at(0)
      healer.record_idle_warning('YOU HAVE BEEN IDLE TOO LONG. PLEASE RESPOND.')
      keep_alive_at(1, 2)

      expect(healer).to have_received(:fput).with('look').once
    end

    it 'ignores the warning quoted by another player' do
      healer.record_idle_warning('Bob says, "YOU HAVE BEEN IDLE TOO LONG. PLEASE RESPOND."')
      keep_alive_at(0)

      expect(healer).not_to have_received(:fput)
    end
  end

  describe '#heal_patient' do
    it 'is false when the patient has no wounds to take' do
      allow(DRCH).to receive(:perceive_health_other).and_return({ 'wounds' => {} })
      allow(DRCH).to receive(:perceive_health).and_return({ 'wounds' => {} })

      expect(build.heal_patient).to be false
    end

    it 'is true once a transfer has started' do
      healer = build
      allow(DRCH).to receive(:perceive_health_other).and_return({ 'wounds' => { 2 => [wound('chest', 2)] } })
      allow(DRCH).to receive(:perceive_health).and_return({ 'wounds' => {} })
      allow(DRC).to receive(:bput).and_return('You feel the transfer beginning')
      allow(healer).to receive(:wait_for_transfers)

      expect(healer.heal_patient).to be true
    end
  end

  describe 'tending the patient' do
    let(:sent) { [] }

    def build_tending
      healer = build
      healer.instance_variable_set(:@tend_bleeders, true)
      healer.instance_variable_set(:@tend_tried, [])
      healer.instance_variable_set(:@settings, OpenStruct.new(worn_trashcan: nil, worn_trashcan_verb: nil))
      healer
    end

    # Answers each command with the reply listed for it; others get no reply.
    def replies(map)
      allow(DRC).to receive(:bput) do |command, *_patterns|
        sent << command
        map.fetch(command, '')
      end
    end

    describe '#tend' do
      it 'tells a body part that is not bleeding from a tended one' do
        replies('tend Xaniste chest' => 'That area is not bleeding.')
        expect(build_tending.tend('chest')).to eq(:nothing)
      end

      it 'is :tended when the game binds the wound' do
        replies('tend Xaniste chest' => 'You work carefully at tending the wound on Xaniste\'s chest.')
        expect(build_tending.tend('chest')).to eq(:tended)
      end

      it 'is :failed when the wound is beyond your skill' do
        replies('tend Xaniste chest' => 'You carelessly attempt to tend the wound.')
        expect(build_tending.tend('chest')).to eq(:failed)
      end

      it 'is :no_reply when no known line comes back' do
        replies({})
        expect(build_tending.tend('chest')).to eq(:no_reply)
      end

      it 'throws away an item it pulled out while it is in hand, then tends again' do
        lines = ['You carefully remove a bolt from Xaniste\'s chest.', 'You work carefully at binding the wound.']
        allow(DRC).to receive(:bput) { lines.shift }
        allow(DRCI).to receive(:in_hands?).with('bolt').and_return(true)
        allow(DRCI).to receive(:dispose_trash)

        expect(build_tending.tend('chest')).to eq(:tended)
        expect(DRCI).to have_received(:dispose_trash).with('bolt', nil, nil)
      end
    end

    describe '#tend_patient' do
      let(:theirs) do
        { 'wounds' => {
          3 => [wound('chest', 3), wound('chest', 3, internal: true)],
          2 => [wound('right arm', 2), wound('left leg', 2, scar: true), wound('back', 2, internal: true), wound('skin', 2)]
        } }
      end

      it 'tries each body part with a fresh external wound once, skipping the skin' do
        replies('tend Xaniste chest' => 'You work carefully at tending.', 'tend Xaniste right arm' => 'That area is not bleeding.')
        healer = build_tending

        healer.tend_patient(theirs)
        healer.tend_patient(theirs)

        expect(sent).to eq(['tend Xaniste chest', 'tend Xaniste right arm'])
      end

      it 'goes on to the next body part after a failed tend' do
        replies('tend Xaniste chest' => 'You foolishly attempt to tend it.', 'tend Xaniste right arm' => 'That area is not bleeding.')

        build_tending.tend_patient(theirs)

        expect(sent).to eq(['tend Xaniste chest', 'tend Xaniste right arm'])
      end

      it 'stops tending the patient this visit after a reply it does not know' do
        replies({})
        allow(DRC).to receive(:message)
        healer = build_tending

        healer.tend_patient(theirs)
        healer.tend_patient(theirs)

        expect(sent).to eq(['tend Xaniste chest'])
      end
    end

    describe '#heal_patient' do
      it 'tends before taking the wounds' do
        healer = build_tending
        allow(DRCH).to receive(:perceive_health_other).and_return({ 'wounds' => { 2 => [wound('chest', 2)] } })
        allow(DRCH).to receive(:perceive_health).and_return({ 'wounds' => {} })
        replies('tend Xaniste chest' => 'You work carefully at tending.', 'transfer Xaniste chest' => 'You feel the transfer beginning')
        allow(healer).to receive(:wait_for_transfers)

        expect(healer.heal_patient).to be true
        expect(sent).to eq(['tend Xaniste chest', 'transfer Xaniste chest'])
      end

      it 'does not tend without heal_other_tend_bleeders' do
        healer = build
        allow(DRCH).to receive(:perceive_health_other).and_return({ 'wounds' => { 2 => [wound('chest', 2)] } })
        allow(DRCH).to receive(:perceive_health).and_return({ 'wounds' => {} })
        replies('transfer Xaniste chest' => 'You feel the transfer beginning')
        allow(healer).to receive(:wait_for_transfers)

        healer.heal_patient

        expect(sent).to eq(['transfer Xaniste chest'])
      end
    end

    it 'tries every body part again on the next visit' do
      DRRoom.pcs = []
      healer = build_waiting
      healer.instance_variable_set(:@tend_tried, ['chest'])

      healer.serve('Xaniste')

      expect(healer.instance_variable_get(:@tend_tried)).to be_empty
    end
  end

  describe '#record_request' do
    it 'queues a listed patient who whispers heal' do
      healer = build_waiting
      healer.record_request(%(<pushBold/>Traveler Xaniste whispers, "heal"<popBold/>))

      expect(healer.instance_variable_get(:@queue)).to eq(['Xaniste'])
      expect(healer.instance_variable_get(:@asked)).to eq(['xaniste'])
    end

    it 'ignores others and whispers quoted in speech' do
      healer = build_waiting
      healer.record_request(%(Bob whispers, "heal"))
      healer.record_request(%(Bob says, "Xaniste whispers, "heal""))
      healer.record_request(%(Xaniste whispers, "heal me later"))

      expect(healer.instance_variable_get(:@queue)).to be_empty
    end

    it 'only notes the request of the patient being healed' do
      healer = build_waiting
      healer.instance_variable_set(:@serving, 'Xaniste')
      healer.record_request(%(Xaniste whispers, "heal"))

      expect(healer.instance_variable_get(:@queue)).to be_empty
      expect(healer.instance_variable_get(:@asked)).to eq(['xaniste'])
    end
  end

  describe '#note_arrivals' do
    it 'queues a listed patient once when they come in, and again after they left' do
      healer = build_waiting
      queue = healer.instance_variable_get(:@queue)

      DRRoom.pcs = %w[Bob Xaniste]
      healer.note_arrivals
      expect(queue).to eq(['Xaniste'])

      queue.clear
      healer.note_arrivals
      expect(queue).to be_empty

      DRRoom.pcs = ['Bob']
      healer.note_arrivals
      DRRoom.pcs = ['Xaniste']
      healer.note_arrivals
      expect(queue).to eq(['Xaniste'])
    end

    it 'does not queue a patient twice' do
      healer = build_waiting
      healer.record_request(%(Rakava whispers, "heal"))
      DRRoom.pcs = ['Rakava']
      healer.note_arrivals

      expect(healer.instance_variable_get(:@queue)).to eq(['Rakava'])
    end
  end

  describe '#serve' do
    before do
      DRRoom.pcs = ['Xaniste']
      allow(DRC).to receive(:wait_for_script_to_complete)
      allow(DRC).to receive(:bput).and_return('You whisper')
    end

    it 'heals yourself after each round that took something, then whispers Done!' do
      healer = build_waiting
      allow(healer).to receive(:heal_patient).and_return(true, false)

      healer.serve('Xaniste')

      expect(healer).to have_received(:heal_patient).twice
      expect(DRC).to have_received(:wait_for_script_to_complete).with('healme').once
      expect(DRC).to have_received(:bput).with('whisper Xaniste Done!', any_args)
      expect(healer.instance_variable_get(:@serving)).to be_nil
    end

    it 'stops after MAX_ROUNDS' do
      healer = build_waiting
      allow(healer).to receive(:heal_patient).and_return(true)

      healer.serve('Xaniste')

      expect(healer).to have_received(:heal_patient).exactly(HealOther::MAX_ROUNDS).times
    end

    it 'says nothing to a patient who did not ask and had nothing to take' do
      healer = build_waiting
      allow(healer).to receive(:heal_patient).and_return(false)

      healer.serve('Xaniste')

      expect(DRC).not_to have_received(:bput)
    end

    it 'whispers Done! to a patient who asked, even with nothing to take' do
      healer = build_waiting
      healer.instance_variable_get(:@asked) << 'xaniste'
      allow(healer).to receive(:heal_patient).and_return(false)

      healer.serve('Xaniste')

      expect(DRC).to have_received(:bput).with('whisper Xaniste Done!', any_args)
      expect(healer.instance_variable_get(:@asked)).to be_empty
    end

    it 'does not touch a patient who has left' do
      healer = build_waiting
      DRRoom.pcs = []
      allow(healer).to receive(:heal_patient)

      healer.serve('Xaniste')

      expect(healer).not_to have_received(:heal_patient)
    end
  end
end
