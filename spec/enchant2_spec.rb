# frozen_string_literal: true

require 'ostruct'

require_relative 'spec_helper'

load_lic_class('enchant2.lic', 'Enchant2')

RSpec.describe Enchant2 do
  let(:earth_trinket) do
    { 'name' => 'an earth trinket', 'noun' => 'bone totem', 'type' => 'artificing', 'chapter' => 2,
      'enchant_stock1_name' => 'permutation', 'enchant_stock1' => 4, 'item' => 16, 'part' => nil }
  end
  let(:holy_focus) do
    { 'name' => 'basic holy ritual focus', 'noun' => 'bone totem', 'type' => 'artificing', 'chapter' => 3,
      'enchant_stock1_name' => 'abolition', 'enchant_stock1' => 2,
      'enchant_stock2_name' => 'congruence', 'enchant_stock2' => 3, 'item' => 16, 'part' => nil }
  end
  let(:strange_arrow) do
    { 'name' => 'strange arrow runestone', 'noun' => 'basic runestone', 'type' => 'artificing', 'chapter' => 6,
      'enchant_stock1_name' => 'permutation', 'enchant_stock1' => 4,
      'enchant_stock2_name' => 'rarefaction', 'enchant_stock2' => 5, 'item' => nil, 'part' => ['runestone'] }
  end
  # A recipe that only names the paradox sigil's catalog number.
  let(:fire_trinket) do
    { 'name' => 'a fire trinket', 'noun' => 'bone totem', 'type' => 'artificing', 'chapter' => 2,
      'enchant_stock1_name' => 'induction', 'enchant_stock1' => 1,
      'enchant_stock2_name' => 'paradox', 'enchant_stock2' => 9, 'item' => 16, 'part' => nil }
  end
  let(:crossing) do
    { 'stock-room' => 14_753, 'tool-room' => 14_754, 'fount' => 3, 'brazier-rooms' => [14_757], 'idle-room' => 14_752 }
  end
  let(:settings) do
    OpenStruct.new(hometown: 'Crossing', crafting_container: 'sack', enchanting_belt: nil,
                   crafting_items_in_container: nil, craft_max_mindstate: 31,
                   sigil_harvest_settings: { 'danger_rooms' => [] })
  end
  let(:messages) { [] }

  def build
    trainer = Enchant2.new(settings)
    allow(trainer).to receive(:message) { |text| messages << text }
    trainer
  end

  # Sigil-scrolls in the bag, by kind; a buy adds what was ordered.
  def stock_sigils(counts)
    allow(DRCI).to receive(:count_items_in_container) do |item, _bag|
      counts.fetch(item.sub(' sigil-scroll', ''), 0)
    end
    allow(DRCC).to receive(:order_enchant) do |_room, number_bought, order_number, _bag, _belt|
      sigil = { 4 => 'permutation', 2 => 'abolition', 3 => 'congruence', 9 => 'paradox', 1 => 'induction' }[order_number]
      counts[sigil] = counts.fetch(sigil, 0) + number_bought
    end
  end

  before do
    $test_data.recipes = OpenStruct.new(crafting_recipes: [earth_trinket, holy_focus, strange_arrow, fire_trinket])
    $test_data.crafting = { 'artificing' => { 'Crossing' => crossing } }
    allow(DRCM).to receive(:wealth).and_return(10_000)
    allow(DRCC).to receive(:fount)
    allow(DRCC).to receive(:stow_crafting_item).and_return(true)
    allow(DRCI).to receive(:dispose_trash)
    allow(DRCT).to receive(:order_item)
    allow(DRC).to receive(:wait_for_script_to_complete)
  end

  describe '#recipe_name_for' do
    it 'follows the tiers of craft.lic' do
      trainer = build
      expect(trainer.recipe_name_for(25)).to eq('a radiant trinket')
      expect(trainer.recipe_name_for(131)).to eq('an earth trinket')
      expect(trainer.recipe_name_for(176)).to eq('basic holy ritual focus')
      expect(trainer.recipe_name_for(5000)).to eq('an electric focus')
    end
  end

  describe '#current_recipe' do
    it "takes the recipe for the Enchanting rank" do
      DRSkill._set_rank('Enchanting', 131)

      expect(build.current_recipe).to eq(earth_trinket)
    end

    it 'takes enchant2_recipe instead, ignoring case' do
      settings.enchant2_recipe = 'Basic Holy Ritual Focus'

      expect(build.current_recipe).to eq(holy_focus)
    end

    it 'says so when no artificing recipe has the name' do
      settings.enchant2_recipe = 'a moon trinket'
      trainer = build

      expect(trainer.current_recipe).to be_nil
      expect(messages.last).to include('a moon trinket')
    end
  end

  describe '#sigil_order_number' do
    it 'finds the catalog number in any recipe taking the sigil' do
      expect(build.sigil_order_number('paradox')).to eq(9)
      expect(build.sigil_order_number('unity')).to be_nil
    end
  end

  describe '#restock?' do
    before do
      allow(DRCI).to receive(:exists?).and_return(true)
    end

    it 'buys nothing when the bag holds what the item takes, and checks the fount' do
      stock_sigils('permutation' => 1)
      trainer = build
      trainer.instance_variable_set(:@info, crossing)

      expect(trainer.restock?(earth_trinket)).to be true
      expect(DRCC).not_to have_received(:order_enchant)
      expect(DRCT).not_to have_received(:order_item)
      expect(DRCC).to have_received(:fount).with(14_754, 1, 3, 2, 'sack', nil, nil)
    end

    it 'buys the sigil-scrolls the bag lacks' do
      stock_sigils('abolition' => 1)
      trainer = build
      trainer.instance_variable_set(:@info, crossing)

      expect(trainer.restock?(holy_focus)).to be true
      expect(DRCC).to have_received(:order_enchant).with(14_753, 1, 3, 'sack', nil)
      expect(DRCC).to have_received(:order_enchant).once
    end

    it 'stops without buying when enchant2_buy_sigils is false' do
      settings.enchant2_buy_sigils = false
      stock_sigils({})
      trainer = build
      trainer.instance_variable_set(:@info, crossing)

      expect(trainer.restock?(earth_trinket)).to be false
      expect(DRCC).not_to have_received(:order_enchant)
      expect(messages.last).to include('1 permutation')
    end

    it 'stops when a bought sigil-scroll does not arrive' do
      allow(DRCI).to receive(:count_items_in_container).and_return(0)
      trainer = build
      trainer.instance_variable_set(:@info, crossing)

      expect(trainer.restock?(earth_trinket)).to be false
      expect(DRCC).not_to have_received(:fount)
    end

    it 'buys a bone totem when the bag has none' do
      stock_sigils('permutation' => 1)
      allow(DRCI).to receive(:exists?).and_return(false, true)
      trainer = build
      trainer.instance_variable_set(:@info, crossing)

      expect(DRCT).to receive(:order_item).with(14_753, 16)
      expect(trainer.restock?(earth_trinket)).to be true
    end

    it 'stops for a base item the society does not sell' do
      stock_sigils('permutation' => 1, 'rarefaction' => 1)
      allow(DRCI).to receive(:exists?).and_return(false)
      trainer = build
      trainer.instance_variable_set(:@info, crossing)

      expect(trainer.restock?(strange_arrow)).to be false
      expect(messages.last).to include('basic runestone')
    end

    it 'withdraws coppers when those on hand would not pay' do
      stock_sigils({})
      allow(DRCM).to receive(:wealth).and_return(100)
      trainer = build
      trainer.instance_variable_set(:@info, crossing)

      expect(DRCM).to receive(:ensure_copper_on_hand).with(3400 + 5000, settings, 'Crossing').and_return(true)
      expect(trainer.restock?(earth_trinket)).to be true
    end
  end

  describe '#make_item?' do
    let(:paradox_wanted) do
      Enchant2::SIGIL_PATTERN.match('You need another paradox secondary sigil to continue the enchanting process.  You believe you can STUDY the sigil and then TRACE it on the unfinished item to prepare it for continued scribing.')
    end
    let(:runs) { [] }

    before do
      allow(DRCC).to receive(:find_enchanting_room).and_return(true)
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 14_758))
      allow(DRRoom).to receive(:room_objs).and_return(["an enchanter's brazier"])
      allow(DRCI).to receive(:in_hands?).with('totem').and_return(true)
    end

    # Each ;enchant run sets the flags its game lines would.
    def enchant_runs(*outcomes)
      allow(DRC).to receive(:wait_for_script_to_complete) do |name, args|
        runs << [name, args]
        outcome = outcomes.shift
        Flags['enchant2-complete'] = true if outcome == :complete
        Flags['enchant2-backlash'] = true if outcome == :backlash
        Flags['enchant2-sigil'] = paradox_wanted if outcome == :wants_paradox
      end
    end

    it 'enchants the recipe and throws the item away' do
      enchant_runs(:complete)
      UserVars.enchant2_failures = 2

      expect(build.make_item?(earth_trinket)).to be true
      expect(runs).to eq([['enchant', [2, 'an earth trinket', 'totem']]])
      expect(DRCI).to have_received(:dispose_trash).with('totem', nil, nil)
      expect(UserVars.enchant2_failures).to eq(0)
    end

    it 'throws nothing away when the item is not in hand' do
      enchant_runs(:complete)
      allow(DRCI).to receive(:in_hands?).with('totem').and_return(false)

      expect(build.make_item?(earth_trinket)).to be true
      expect(DRCI).not_to have_received(:dispose_trash)
    end

    it 'buys a sigil the game asks for and resumes at the same brazier' do
      enchant_runs(:wants_paradox, :complete)
      stock_sigils({})
      trainer = build
      trainer.instance_variable_set(:@info, crossing)

      expect(DRCT).to receive(:walk_to).with(14_758).and_return(true)
      expect(trainer.make_item?(fire_trinket)).to be true
      expect(DRCC).to have_received(:order_enchant).with(14_753, 1, 9, 'sack', nil)
      expect(runs.last).to eq(['enchant', %w[resume totem]])
    end

    it 'clears the brazier, keeping the fount, when the enchant stops for another reason' do
      enchant_runs(:stopped)
      allow(DRC).to receive(:bput) do |command, *_patterns|
        case command
        when "look on enchanter's brazier" then 'On the enchanter\'s brazier you see a bone totem and a fragile mana fount.'
        when "clean enchanter's brazier" then 'You prepare to clean off the brazier, though you are fairly certain it will destroy whatever is on it.'
        when /^get / then 'You get a thing from the enchanter\'s brazier.'
        else ''
        end
      end

      expect(build.make_item?(earth_trinket)).to be false
      expect(DRC).to have_received(:bput).with('get totem from enchanter\'s brazier', any_args)
      expect(DRC).to have_received(:bput).with('get fount from enchanter\'s brazier', any_args)
      expect(DRCC).to have_received(:stow_crafting_item).with('fount', 'sack', nil)
      expect(DRCI).to have_received(:dispose_trash).with('totem', nil, nil)
      expect(UserVars.enchant2_failures).to eq(1)
    end

    it 'does not resume for a sigil the bag still holds' do
      enchant_runs(:wants_paradox)
      stock_sigils('paradox' => 1)
      allow(DRC).to receive(:bput).and_return('There is nothing on there.')

      expect(build.make_item?(fire_trinket)).to be false
      expect(runs.size).to eq(1)
    end

    it 'stops after a backlash' do
      enchant_runs(:backlash)

      expect(build.make_item?(earth_trinket)).to be false
      expect(UserVars.enchant2_failures).to eq(1)
    end

    it 'stops when there is no free brazier' do
      allow(DRCC).to receive(:find_enchanting_room).and_return(false)

      expect(build.make_item?(earth_trinket)).to be false
      expect(DRC).not_to have_received(:wait_for_script_to_complete)
    end
  end

  describe '#train' do
    before do
      DRSkill._set_rank('Enchanting', 131)
    end

    it 'makes items until Enchanting reaches craft_max_mindstate' do
      trainer = build
      allow(trainer).to receive(:restock?).and_return(true)
      allow(trainer).to receive(:make_item?) { DRSkill._set_xp('Enchanting', DRSkill.getxp('Enchanting') + 12) }

      trainer.train(10)

      expect(trainer).to have_received(:make_item?).exactly(3).times
      expect(messages.last).to eq('Made 3 items.')
    end

    it 'makes at most count items' do
      trainer = build
      allow(trainer).to receive(:restock?).and_return(true)
      allow(trainer).to receive(:make_item?).and_return(true)

      trainer.train(2)

      expect(trainer).to have_received(:make_item?).twice
    end

    it 'does nothing after MAX_FAILURES failed runs in a row' do
      UserVars.enchant2_failures = Enchant2::MAX_FAILURES
      trainer = build
      allow(trainer).to receive(:make_item?)

      trainer.train(10)

      expect(trainer).not_to have_received(:make_item?)
      expect(messages.last).to include(';enchant2 reset')
    end
  end

  describe '#run' do
    it 'passes the stock and minutes of harvest below on' do
      trainer = build
      allow(trainer).to receive(:harvest)

      trainer.run(OpenStruct.new(harvest: 'harvest', below: 'below', stock: '10', minutes: '5'))
      trainer.run(OpenStruct.new(harvest: 'harvest', below: 'below', stock: '10'))
      trainer.run(OpenStruct.new(harvest: 'harvest', minutes: '5'))

      expect(trainer).to have_received(:harvest).with(5, 10)
      expect(trainer).to have_received(:harvest).with(20, 10)
      expect(trainer).to have_received(:harvest).with(5, nil)
    end
  end

  describe '#harvest' do
    before do
      DRSkill._set_rank('Enchanting', 200)
      $test_data.sigils = OpenStruct.new(SigilInfo: {
        'Crossing' => {
          'abolition'  => { 'summer' => [1, 2, 3], 'fall' => [] },
          'congruence' => { 'summer' => [4], 'fall' => [] }
        }
      })
    end

    it 'harvests the sigil the recipe takes that you hold fewest of' do
      allow(DRC).to receive(:bput).with('time', anything).and_return('It is currently summer and it is early morning.')
      stock_sigils('abolition' => 2, 'congruence' => 0)

      expect(DRC).to receive(:wait_for_script_to_complete).with('sigilharvest', ['Crossing', 'congruence', 75, 20])
      build.harvest(20)
    end

    it 'harvests any sigil when none the recipe takes grows this season' do
      allow(DRC).to receive(:bput).with('time', anything).and_return('It is currently fall and it is noon.')
      settings.enchant2_harvest_precision = 80

      expect(DRC).to receive(:wait_for_script_to_complete).with('sigilharvest', ['Crossing', 'random', 80, 30])
      build.harvest(30)
    end

    context 'with below' do
      it 'does not harvest while the bag holds that many of each sigil the recipe takes' do
        allow(DRC).to receive(:bput).with('time', anything).and_return('It is currently summer and it is early morning.')
        stock_sigils('abolition' => 10, 'congruence' => 12)

        expect(DRC).not_to receive(:wait_for_script_to_complete)
        build.harvest(20, 10)
        expect(messages.last).to eq('Enough sigil-scrolls (10 abolition, 12 congruence); not harvesting.')
      end

      it 'harvests the sigil that has run low' do
        allow(DRC).to receive(:bput).with('time', anything).and_return('It is currently summer and it is early morning.')
        stock_sigils('abolition' => 9, 'congruence' => 12)

        expect(DRC).to receive(:wait_for_script_to_complete).with('sigilharvest', ['Crossing', 'abolition', 75, 20])
        build.harvest(20, 10)
      end

      it 'does not harvest other sigils when none the recipe takes grows this season' do
        allow(DRC).to receive(:bput).with('time', anything).and_return('It is currently fall and it is noon.')

        expect(DRC).not_to receive(:wait_for_script_to_complete)
        build.harvest(20, 10)
        expect(messages.last).to include('not harvesting')
      end
    end

    it 'does not start sigilharvest without sigil_harvest_settings' do
      settings.sigil_harvest_settings = nil

      expect(DRC).not_to receive(:wait_for_script_to_complete)
      build.harvest(20)
      expect(messages.last).to include('sigil_harvest_settings')
    end
  end
end
