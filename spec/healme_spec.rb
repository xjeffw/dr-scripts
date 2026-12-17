require 'spec_helper'

# healme.lic heals the character's own wounds. While it waits on a cast it
# listens to the raw game stream (a DownstreamHook plus two Flags) for the
# game's "wounds/scars ... fully healed", "bandages ... fall apart", "cured of
# all disease" and "spell flushes all poison" lines. These specs check that
# only the game's own lines change what healme does next, and that the same
# words inside other players' speech, whispers or ESP do not.
describe 'healme.lic' do
  before(:all) do
    load_lic_class('healme.lic', 'HealMe')
  end

  let(:healme) { HealMe.allocate }
  let(:chest_internal_wound) do
    OpenStruct.new(body_part: 'chest', location: 'internal', type: 'wound', severity: 4, scar?: false)
  end
  let(:chest_lodged) do
    OpenStruct.new(body_part: 'chest', location: 'external', type: 'wound', severity: 3, scar?: false)
  end

  before do
    $debug_mode_healme = false
    allow(DownstreamHook).to receive(:add) { |_name, action| @wounds_healed_hook = action }
    allow(DownstreamHook).to receive(:remove)
    allow(healme).to receive(:attend_vitals)
    healme.reset_health_flags
    healme.register_wounds_healed_hook
  end

  # Feed one raw server line the way Lich does: DRParser.check_events tests it
  # against every registered Flags matcher, and the DownstreamHook sees it too.
  def deliver(line)
    Flags.matchers.each do |key, regexes|
      regexes.each do |regex|
        if (match = line.match(regex))
          Flags[key] = match
          break
        end
      end
    end
    @wounds_healed_hook.call(line)
  end

  # The same text spoken by another player, in the raw XML shapes the hook and
  # Flags see and in their stripped forms.
  def player_shapes(text)
    [
      %(<pushStream id="thoughts"/>[General][Mallory] "#{text}"<popStream/>),
      %([General][Mallory] "#{text}"),
      %(<preset id='speech'>Mallory says</preset>, "#{text}"),
      %(Mallory says, "#{text}"),
      %(<pushStream id="whispers"/><preset id="whisper">Mallory whispers,</preset> "#{text}"),
      %(Mallory whispers, "#{text}")
    ]
  end

  def heals_chest_wound?
    healed = []
    allow(healme).to receive(:heal_wound) { |wound| healed << wound }
    healme.heal_wounds({ 4 => [chest_internal_wound] })
    healed.include?(chest_internal_wound)
  end

  describe 'fully healed wounds' do
    let(:healed_line) { 'The internal wounds to your chest are fully healed.' }

    it 'heals a wound when nothing said it was healed' do
      deliver('You feel a little better.')

      expect(heals_chest_wound?).to be(true)
    end

    it 'skips a wound the game says is fully healed' do
      deliver(healed_line)

      expect(heals_chest_wound?).to be(false)
    end

    it 'skips a wound the game says is fully healed behind a leading tag' do
      deliver("<pushBold/>#{healed_line}")

      expect(heals_chest_wound?).to be(false)
    end

    it 'reads each body part from a list in the "appear completely healed" wording' do
      deliver('The internal wounds on your neck, chest and left arm appear completely healed.')

      expect(heals_chest_wound?).to be(false)
      expect(healme.instance_variable_get(:@healed_wounds).keys)
        .to contain_exactly('neck|internal|wound', 'chest|internal|wound', 'left arm|internal|wound')
    end

    it 'still heals the wound when another player says or thinks the healed line' do
      player_shapes(healed_line).each { |line| deliver(line) }

      expect(healme.instance_variable_get(:@healed_wounds)).to be_empty
      expect(heals_chest_wound?).to be(true)
    end
  end

  describe 'bandages falling apart' do
    let(:fall_apart_line) { 'The bandages binding your chest become useless and fall apart.' }

    def tends_chest?
      tended = []
      allow(healme).to receive(:tend_wound) { |wound| tended << wound }
      healme.tend_wounds({ 3 => [chest_lodged] })
      tended.include?(chest_lodged)
    end

    before { healme.instance_variable_get(:@tended_wounds)['chest'] = true }

    it 'tends the wound again after the game says its bandages fell apart' do
      deliver("<pushBold/>#{fall_apart_line}")

      expect(tends_chest?).to be(true)
    end

    it 'keeps the wound tended when another player says the bandage line' do
      player_shapes(fall_apart_line).each { |line| deliver(line) }

      expect(tends_chest?).to be(false)
    end
  end

  describe 'disease cured' do
    let(:cured_line) { 'You feel completely cured of all disease.' }

    before { healme.instance_variable_set(:@diseased, true) }

    it 'stops treating the character as diseased after the game line' do
      deliver(cured_line)

      expect(healme.diseased?).to be(false)
    end

    it 'stops treating the character as diseased after the game line behind a leading tag' do
      deliver("<pushBold/>#{cured_line}")

      expect(healme.diseased?).to be(false)
    end

    it 'stays diseased when another player says the cured line' do
      player_shapes(cured_line).each { |line| deliver(line) }

      expect(Flags['healme-cured-disease']).to be(false)
      expect(healme.diseased?).to be(true)
    end
  end

  # The exact game line is not in the log corpus, so the pattern keeps
  # accepting any unquoted text before the phrase, as the old one did.
  describe 'poison flushed flag' do
    it 'fires on the game line, with or without unquoted text or tags before it' do
      ['Your spell flushes all poison from your body.',
       '<pushBold/>Your spell flushes all poison from your body.',
       'Some unquoted lead-in, and your spell flushes all poison from your body.'].each do |line|
        Flags.reset('healme-flushed-poison')
        deliver(line)

        expect(Flags['healme-flushed-poison']).to be_truthy, line
      end
    end

    it 'does not fire when another player says the line' do
      player_shapes('Your spell flushes all poison from your body.').each { |line| deliver(line) }

      expect(Flags['healme-flushed-poison']).to be(false)
    end
  end

  # An Empath with Heal Wounds but not Heal Scars yet. Scars used to stay in
  # the wounds to heal: each one only warned, but counted towards
  # max_wounds_to_heal_between_perceives, so wounds ranked behind three scars
  # were never healed and heal_self perceived health forever.
  describe 'wounds no configured spell heals' do
    let(:messages) { [] }
    let(:healed) { [] }
    let(:perceives) { [] }

    def wound(body_part, severity, scar: false, internal: false)
      OpenStruct.new(body_part: body_part, severity: severity, scar?: scar, internal?: internal,
                     location: internal ? 'internal' : 'external', type: scar ? 'scar' : 'wound',
                     bleeding_rate: nil)
    end

    def health(wounds)
      { 'wounds' => wounds.group_by(&:severity), 'bleeders' => {}, 'parasites' => {},
        'lodged' => {}, 'poisoned' => false, 'diseased' => false }
    end

    # Each perceive returns the next list of wounds; a perceive past the last
    # one fails the example instead of looping forever.
    def perceive_returns(*wound_lists)
      allow(DRCH).to receive(:perceive_health) do
        perceives << true
        raise 'heal_self kept perceiving' if perceives.length > wound_lists.length

        health(wound_lists[perceives.length - 1])
      end
    end

    let(:scars) { ['right leg', 'left leg', 'chest'].map { |part| wound(part, 4, scar: true) } }
    let(:arm_wound) { wound('right arm', 4) }

    before do
      DRStats.health = 100
      healme.instance_variable_set(:@spells, { 'Heal Wounds' => {} })
      healme.instance_variable_set(:@warned_no_spell, {})
      healme.instance_variable_set(:@wound_severity_threshold, 0)
      healme.instance_variable_set(:@body_parts_not_to_heal, [])
      healme.instance_variable_set(:@max_wounds_to_heal_between_perceives, 3)
      allow(DRC).to receive(:message) { |message| messages << message }
      allow(healme).to receive(:heal_wound) { |each_wound| healed << each_wound }
    end

    it 'heals the wounds ranked behind scars it cannot heal, then stops' do
      perceive_returns(scars + [arm_wound], scars)

      healme.heal_self

      expect(healed).to eq([arm_wound])
      expect(perceives.length).to eq(2)
    end

    it 'stops at once when only scars are left, warning once' do
      perceive_returns(scars)

      healme.heal_self

      expect(healed).to be_empty
      expect(messages.grep(/'Heal Scars' is neither configured/).length).to eq(1)
    end

    it 'heals scars once Heal Scars is configured' do
      healme.instance_variable_get(:@spells)['Heal Scars'] = {}
      perceive_returns(scars, [])

      healme.heal_self

      expect(healed).to eq(scars)
      expect(messages).to be_empty
    end
  end

  # tend_bleeders_first tends each bleeder (training First Aid) before healing it;
  # tend_beyond_skill also tries bleeders above the First Aid skill DRCH asks for.
  describe 'tending bleeders first' do
    let(:calls) { [] }
    let(:perceives) { [] }

    def bleeder(body_part, internal: false, tendable: false)
      OpenStruct.new(body_part: body_part, severity: 3, bleeding_rate: 'slight', bleeding?: true,
                     internal?: internal, scar?: false, tendable?: tendable,
                     location: internal ? 'internal' : 'external', type: 'wound')
    end

    def health(bleeders)
      { 'wounds' => {}, 'bleeders' => bleeders.group_by(&:severity), 'parasites' => {},
        'lodged' => {}, 'poisoned' => false, 'diseased' => false }
    end

    def perceive_returns(*bleeder_lists)
      allow(DRCH).to receive(:perceive_health) do
        perceives << true
        raise 'heal_self kept perceiving' if perceives.length > bleeder_lists.length

        health(bleeder_lists[perceives.length - 1])
      end
    end

    def settings(tend_first: true, beyond_skill: false)
      healme.instance_variable_set(:@tend_bleeders_first, tend_first)
      healme.instance_variable_set(:@tend_beyond_skill, beyond_skill)
    end

    before do
      DRStats.health = 100
      healme.instance_variable_set(:@settings, OpenStruct.new(health_threshold: 0))
      healme.instance_variable_set(:@spells, { 'Heal Wounds' => {} })
      healme.instance_variable_set(:@warned_no_spell, {})
      healme.instance_variable_set(:@wound_severity_threshold, 0)
      healme.instance_variable_set(:@body_parts_not_to_heal, [])
      healme.instance_variable_set(:@max_wounds_to_heal_between_perceives, 3)
      allow(healme).to receive(:heal_wound) { |wound| calls << [:heal, wound.body_part] }
      allow(DRCH).to receive(:bind_wound) do |part|
        calls << [:tend, part]
        true
      end
    end

    it 'tends a bleeder before healing it' do
      settings
      perceive_returns([bleeder('right arm', tendable: true)], [])

      healme.heal_self

      expect(calls).to eq([[:tend, 'right arm'], [:heal, 'right arm']])
    end

    it 'only heals the bleeder without tend_bleeders_first' do
      settings(tend_first: false)
      perceive_returns([bleeder('right arm', tendable: true)], [])

      healme.heal_self

      expect(calls).to eq([[:heal, 'right arm']])
    end

    it 'leaves a bleeder beyond its First Aid skill without tend_beyond_skill' do
      settings
      perceive_returns([bleeder('right arm')], [])

      healme.heal_self

      expect(calls).to eq([[:heal, 'right arm']])
    end

    it 'tends a bleeder beyond its First Aid skill with tend_beyond_skill' do
      settings(beyond_skill: true)
      perceive_returns([bleeder('right arm')], [])

      healme.heal_self

      expect(calls).to eq([[:tend, 'right arm'], [:heal, 'right arm']])
    end

    it 'does not try a failed tend again' do
      settings(beyond_skill: true)
      allow(DRCH).to receive(:bind_wound) do |part|
        calls << [:tend, part]
        false
      end
      perceive_returns([bleeder('right arm')], [bleeder('right arm')], [])

      healme.heal_self

      expect(calls).to eq([[:tend, 'right arm'], [:heal, 'right arm'], [:heal, 'right arm']])
    end

    it 'leaves internal bleeding and the skin to the spells, even beyond skill' do
      settings(beyond_skill: true)

      healme.tend_bleeders({ 3 => [bleeder('chest', internal: true), bleeder('skin')] })

      expect(calls).to be_empty
    end

    it 'does not tend while vitality is low' do
      settings
      DRStats.health = 40

      healme.tend_bleeders({ 3 => [bleeder('right arm', tendable: true)] })

      expect(calls).to be_empty
    end
  end

  # The hook clears @poisoned when the flushed flag is set, so the next
  # attend_vitals does not cast Flush Poisons again before a perceive.
  describe 'poison flushed' do
    let(:casts) { [] }

    before do
      DRStats.health = 100
      healme.instance_variable_set(:@settings, OpenStruct.new(health_threshold: 50))
      allow(healme).to receive(:attend_vitals).and_call_original
      allow(healme).to receive(:use_heal_over_time_spells?).and_return(false)
      allow(healme).to receive(:cast_spell_or_warn) { |spell_name, _message| casts << spell_name }
      healme.instance_variable_set(:@poisoned, true)
    end

    it 'keeps flushing poison while nothing says it is gone' do
      deliver('You feel a little better.')
      healme.attend_vitals

      expect(healme.poisoned?).to be(true)
      expect(casts).to eq(['Flush Poisons'])
    end

    it 'stops flushing poison once the spell has flushed it' do
      deliver('Your spell flushes all poison from your body.')
      healme.attend_vitals

      expect(healme.poisoned?).to be(false)
      expect(casts).to be_empty
    end
  end
end
