require "test_helper"

class RecurringTransaction::IdentifierTest < ActiveSupport::TestCase
  def setup
    @family = families(:dylan_family)
    @identifier = RecurringTransaction::Identifier.new(@family)
    @family.recurring_transactions.destroy_all
  end

  test "investment account activity is not offered as a bill or an income source" do
    # Brokerage and retirement feeds deliver dividends, reinvestments and
    # payroll contributions as plain Transaction rows, monthly and tightly
    # clustered -- the exact shape the detector looks for.
    investment = accounts(:investment)
    assert_equal "Investment", investment.accountable_type

    3.times do |i|
      # A monthly dividend reinvestment: looks exactly like a subscription.
      investment.entries.create!(
        date: (i + 1).months.ago.to_date,
        amount: 7.24,
        currency: "USD",
        name: "REINVESTMENT FIDELITY US BOND INDEX",
        entryable: Transaction.new
      )

      # A payroll 401k contribution: an inflow, so it reads as recurring income.
      investment.entries.create!(
        date: (i + 1).months.ago.to_date,
        amount: -437.50,
        currency: "USD",
        name: "LEGAL & GENERAL S&P DC CIT",
        entryable: Transaction.new
      )
    end

    # Crypto is excluded by the same constant. Without its own entries the test
    # would still pass if "Crypto" were dropped from NON_BILLABLE_ACCOUNTABLE_TYPES.
    crypto = accounts(:crypto)
    assert_equal "Crypto", crypto.accountable_type

    3.times do |i|
      crypto.entries.create!(
        date: (i + 1).months.ago.to_date, amount: 12.50, currency: "USD",
        name: "EXCHANGE TRADING FEE", entryable: Transaction.new
      )
      crypto.entries.create!(
        date: (i + 1).months.ago.to_date, amount: -60.00, currency: "USD",
        name: "STAKING REWARD", entryable: Transaction.new
      )
    end

    bill_names = @identifier.candidate_patterns(sign: :outflow, min_occurrences: 2).map { |p| p[:name] }
    assert_not_includes bill_names, "REINVESTMENT FIDELITY US BOND INDEX"
    assert_not_includes bill_names, "EXCHANGE TRADING FEE"

    income_names = @identifier.income_source_candidates(min_occurrences: 2).map { |c| c[:name] }
    assert_not_includes income_names, "LEGAL & GENERAL S&P DC CIT"
    assert_not_includes income_names, "STAKING REWARD"

    # And the automatic pipeline does not create series for them either.
    assert_no_difference "@family.recurring_transactions.count" do
      @identifier.identify_recurring_patterns
    end
  end

  test "candidate_patterns offers undeclared recurring shapes and skips claimed, junk, and wrong-sign ones" do
    account = @family.accounts.first

    # An undeclared recurring charge: two occurrences on the same day.
    2.times do |i|
      account.entries.create!(
        date: (i + 1).months.ago.to_date,
        amount: 45.00,
        currency: "USD",
        name: "City Water",
        entryable: Transaction.create!(category: categories(:food_and_drink))
      )
    end

    # A recurring deposit: inflow, so an income candidate only.
    2.times do |i|
      account.entries.create!(
        date: (i + 1).months.ago.to_date,
        amount: -1840.00,
        currency: "USD",
        name: "ACME PAYROLL",
        entryable: Transaction.create!(category: categories(:food_and_drink))
      )
    end

    # A penny sweep recurs but is never worth offering.
    2.times do |i|
      account.entries.create!(
        date: (i + 1).months.ago.to_date,
        amount: 0.01,
        currency: "USD",
        name: "To Car Vault",
        entryable: Transaction.create!(category: categories(:food_and_drink))
      )
    end

    # An already-declared charge must not be re-offered.
    2.times do |i|
      account.entries.create!(
        date: (i + 1).months.ago.to_date,
        amount: 90.00,
        currency: "USD",
        name: "Internet Co",
        entryable: Transaction.create!(category: categories(:food_and_drink))
      )
    end
    @family.recurring_transactions.create!(
      name: "Internet Co",
      account: account,
      amount: 90.00,
      currency: "USD",
      expected_day_of_month: 15,
      last_occurrence_date: 1.month.ago.to_date,
      next_expected_date: 1.month.from_now.to_date,
      status: "active",
      manual: true
    )

    bill_names = @identifier.candidate_patterns(sign: :outflow).map { |pattern| pattern[:name] }
    income_names = @identifier.candidate_patterns(sign: :inflow).map { |pattern| pattern[:name] }

    assert_includes bill_names, "City Water"
    assert_not_includes bill_names, "ACME PAYROLL", "inflows are not bill candidates"
    assert_not_includes bill_names, "To Car Vault", "sub-dollar patterns are junk"
    assert_not_includes bill_names, "Internet Co", "declared series are not re-offered"
    assert_equal [ "ACME PAYROLL" ], income_names
  end

  test "income_source_candidates surfaces a variable weekly paycheck the pattern gate cannot see" do
    account = @family.accounts.first

    # Weekly pay, hours-driven amounts: no amount cluster, no stable day of month.
    [ [ 63, 1199.0 ], [ 56, 1393.75 ], [ 49, 1996.81 ], [ 42, 434.95 ], [ 35, 1254.77 ] ].each do |days_ago, amount|
      account.entries.create!(
        date: days_ago.days.ago.to_date,
        amount: -amount,
        currency: "USD",
        name: "ACME PAYROLL",
        entryable: Transaction.create!(category: categories(:food_and_drink))
      )
    end

    # Interest pennies recur but are never a payday.
    2.times do |i|
      account.entries.create!(
        date: (i + 1).months.ago.end_of_month,
        amount: -0.31,
        currency: "USD",
        name: "Interest earned",
        entryable: Transaction.create!(category: categories(:food_and_drink))
      )
    end

    candidates = @identifier.income_source_candidates

    assert_equal [ "ACME PAYROLL" ], candidates.map { |candidate| candidate[:name] }
    assert_equal 5, candidates.first[:occurrence_count]
    assert @identifier.candidate_patterns(sign: :inflow).none? { |pattern| pattern[:occurrence_count] == 5 },
           "the amount-cluster path cannot see the whole variable-pay source; the source path must"
  end

  test "income_source_candidates skips sources already declared as income regardless of amount" do
    account = @family.accounts.first

    [ [ 40, 1500.0 ], [ 26, 900.0 ], [ 12, 2100.0 ] ].each do |days_ago, amount|
      account.entries.create!(
        date: days_ago.days.ago.to_date,
        amount: -amount,
        currency: "USD",
        name: "ACME PAYROLL",
        entryable: Transaction.create!(category: categories(:food_and_drink))
      )
    end

    @family.recurring_transactions.create!(
      name: "ACME PAYROLL",
      account: account,
      amount: -1800.00,
      currency: "USD",
      bill_type: "income",
      expected_day_of_month: 15,
      last_occurrence_date: 12.days.ago.to_date,
      next_expected_date: Date.current + 2,
      status: "active",
      manual: true
    )

    assert_empty @identifier.income_source_candidates
  end

  test "candidate_patterns needs only two consistent occurrences while identify still needs three" do
    account = @family.accounts.first

    2.times do |i|
      account.entries.create!(
        date: (i + 1).months.ago.to_date,
        amount: 45.00,
        currency: "USD",
        name: "City Water",
        entryable: Transaction.create!(category: categories(:food_and_drink))
      )
    end

    assert_equal 1, @identifier.candidate_patterns(sign: :outflow).size
    assert_equal 0, @identifier.identify_recurring_patterns
  end

  test "identifies recurring pattern with transactions on similar days mid-month" do
    account = @family.accounts.first
    merchant = merchants(:netflix)

    # Create 3 transactions on days 5, 6, 7 (clearly clustered)
    [ 5, 6, 7 ].each_with_index do |day, i|
      transaction = Transaction.create!(
        merchant: merchant,
        category: categories(:food_and_drink)
      )
      account.entries.create!(
        date: i.months.ago.beginning_of_month + (day - 1).days,
        amount: 15.99,
        currency: "USD",
        name: "Netflix Subscription",
        entryable: transaction
      )
    end

    patterns_count = @identifier.identify_recurring_patterns

    assert_equal 1, patterns_count
    assert_equal 1, @family.recurring_transactions.count

    recurring = @family.recurring_transactions.first
    assert_equal merchant, recurring.merchant
    assert_equal 15.99, recurring.amount
    assert_in_delta 6, recurring.expected_day_of_month, 1  # Should be around day 6
  end

  test "identifies recurring pattern with transactions wrapping month boundary" do
    account = @family.accounts.first
    merchant = merchants(:netflix)

    # Create 3 transactions on days 30, 31, 1 (wraps around month boundary)
    dates = [
      2.months.ago.end_of_month - 1.day,  # Day 30
      1.month.ago.end_of_month,           # Day 31
      Date.current.beginning_of_month     # Day 1
    ]

    dates.each do |date|
      transaction = Transaction.create!(
        merchant: merchant,
        category: categories(:food_and_drink)
      )
      account.entries.create!(
        date: date,
        amount: 15.99,
        currency: "USD",
        name: "Netflix Subscription",
        entryable: transaction
      )
    end

    patterns_count = @identifier.identify_recurring_patterns

    assert_equal 1, patterns_count, "Should identify pattern wrapping month boundary"
    assert_equal 1, @family.recurring_transactions.count

    recurring = @family.recurring_transactions.first
    assert_equal merchant, recurring.merchant
    assert_equal 15.99, recurring.amount
    # Add validation that expected_day is near 31 or 1, not mid-month
    assert_includes [ 30, 31, 1 ], recurring.expected_day_of_month,
      "Expected day should be near month boundary (30, 31, or 1), not mid-month. Got: #{recurring.expected_day_of_month}"
  end

  test "identifies recurring pattern with transactions spanning end and start of month" do
    account = @family.accounts.first
    merchant = merchants(:netflix)

    # Days 30, 31, 1 and 2: all within the 2-day tolerance of the expected
    # day ON THE CIRCLE, which is what makes a month-boundary biller one
    # pattern. (A wider wobble is deliberately no longer a pattern:
    # consistency is per-occurrence, not on average.)
    dates = [
      Date.new(2026, 5, 30),
      Date.new(2026, 5, 31),
      Date.new(2026, 7, 1),
      Date.new(2026, 8, 2)
    ]

    dates.each do |date|
      transaction = Transaction.create!(
        merchant: merchant,
        category: categories(:food_and_drink)
      )
      account.entries.create!(
        date: date,
        amount: 15.99,
        currency: "USD",
        name: "Netflix Subscription",
        entryable: transaction
      )
    end

    patterns_count = travel_to(Date.new(2026, 8, 13)) { @identifier.identify_recurring_patterns }

    assert_equal 1, patterns_count, "Should identify pattern with circular clustering at month boundary"
    assert_equal 1, @family.recurring_transactions.count

    recurring = @family.recurring_transactions.first
    assert_equal merchant, recurring.merchant
    assert_equal 15.99, recurring.amount
    # Validate expected_day falls within the cluster range (28-31 or 1-2), not an outlier like day 15
    assert_includes (28..31).to_a + [ 1, 2 ], recurring.expected_day_of_month,
      "Expected day should be within cluster range (28-31 or 1-2), not mid-month. Got: #{recurring.expected_day_of_month}"
  end

  test "does not identify pattern when days are not clustered" do
    account = @family.accounts.first
    merchant = merchants(:netflix)

    # Create 3 transactions on days 1, 15, 30 (widely spread, should not cluster)
    [ 1, 15, 30 ].each_with_index do |day, i|
      transaction = Transaction.create!(
        merchant: merchant,
        category: categories(:food_and_drink)
      )
      account.entries.create!(
        date: i.months.ago.beginning_of_month + (day - 1).days,
        amount: 15.99,
        currency: "USD",
        name: "Netflix Subscription",
        entryable: transaction
      )
    end

    patterns_count = @identifier.identify_recurring_patterns

    assert_equal 0, patterns_count
    assert_equal 0, @family.recurring_transactions.count
  end

  test "does not identify pattern with fewer than 3 occurrences" do
    account = @family.accounts.first
    merchant = merchants(:netflix)

    # Create only 2 transactions
    [ 5, 6 ].each_with_index do |day, i|
      transaction = Transaction.create!(
        merchant: merchant,
        category: categories(:food_and_drink)
      )
      account.entries.create!(
        date: i.months.ago.beginning_of_month + (day - 1).days,
        amount: 15.99,
        currency: "USD",
        name: "Netflix Subscription",
        entryable: transaction
      )
    end

    patterns_count = @identifier.identify_recurring_patterns

    assert_equal 0, patterns_count
    assert_equal 0, @family.recurring_transactions.count
  end

  test "updates existing recurring transaction when pattern is found again" do
    account = @family.accounts.first
    merchant = merchants(:amazon)  # Use different merchant to avoid fixture conflicts

    # Create initial recurring transaction
    existing = @family.recurring_transactions.create!(
      account: account,
      merchant: merchant,
      amount: 29.99,
      currency: "USD",
      expected_day_of_month: 15,
      last_occurrence_date: 2.months.ago.to_date,
      next_expected_date: 1.month.ago.to_date,
      occurrence_count: 2,
      status: "active"
    )

    # Create 3 new transactions on similar clustered days
    [ 0, 1, 2 ].each do |months_ago|
      transaction = Transaction.create!(
        merchant: merchant,
        category: categories(:food_and_drink)
      )
      account.entries.create!(
        date: months_ago.months.ago.beginning_of_month + 14.days,  # Day 15
        amount: 29.99,
        currency: "USD",
        name: "Amazon Purchase",
        entryable: transaction
      )
    end

    assert_no_difference "@family.recurring_transactions.count" do
      @identifier.identify_recurring_patterns
    end

    recurring = @family.recurring_transactions.first
    assert_equal existing.id, recurring.id, "Should update existing recurring transaction"
    assert_equal "active", recurring.status
    # Verify last_occurrence_date was updated
    assert recurring.last_occurrence_date >= 2.months.ago.to_date
  end

  test "identifies name patterns without per-pattern recurring transaction lookups" do
    account = @family.accounts.first
    names = Array.new(4) { |index| "Performance Subscription #{index}" }

    names.each_with_index do |name, index|
      create_name_pattern_entries(
        account: account,
        name: name,
        amount: 40 + index,
        day: 5
      )
    end

    queries = capture_sql_queries do
      assert_equal names.size, @identifier.identify_recurring_patterns
    end

    recurring_lookup_queries = queries.grep(
      /SELECT "recurring_transactions"\.\* FROM "recurring_transactions" WHERE .*"recurring_transactions"\."name" = .*LIMIT/
    )

    assert_empty recurring_lookup_queries
    assert_equal names.size, @family.recurring_transactions.where(name: names).count
  end

  test "claims the nearest existing series per amount cluster without per-pattern lookups" do
    account = @family.accounts.first
    name = "Tiered Performance Subscription"

    # Two tiers under one identity: the second carries a dedup_scope
    # discriminator, exactly as the detector stamps it.
    recurring_transactions = [ 40, 55 ].map do |amount|
      create_name_pattern_entries(
        account: account,
        name: name,
        amount: amount,
        day: 5
      )

      @family.recurring_transactions.create!(
        account: account,
        name: name,
        amount: amount,
        dedup_scope: amount == 40 ? "" : amount.to_s,
        currency: "USD",
        expected_day_of_month: 5,
        last_occurrence_date: 4.months.ago.to_date,
        next_expected_date: 1.month.from_now.to_date,
        occurrence_count: 1,
        status: "active"
      )
    end

    queries = nil
    assert_no_difference -> { @family.recurring_transactions.count } do
      queries = capture_sql_queries do
        @identifier.identify_recurring_patterns
      end
    end

    recurring_lookup_queries = queries.grep(
      /SELECT "recurring_transactions"\.\* FROM "recurring_transactions" WHERE .*"recurring_transactions"\."name" = .*LIMIT/
    )

    assert_empty recurring_lookup_queries
    recurring_transactions.each do |recurring|
      assert_equal 3, recurring.reload.occurrence_count
    end
  end

  test "refreshes claimed series without per-series recurrence rule or account lookups" do
    account = @family.accounts.first
    names = Array.new(3) { |index| "Claimed Performance Subscription #{index}" }

    names.each_with_index do |name, index|
      create_name_pattern_entries(account: account, name: name, amount: 40 + index, day: 5)

      @family.recurring_transactions.create!(
        account: account,
        name: name,
        amount: 40 + index,
        currency: "USD",
        expected_day_of_month: 5,
        last_occurrence_date: 4.months.ago.to_date,
        next_expected_date: 1.month.from_now.to_date,
        occurrence_count: 1,
        status: "active"
      )
    end

    queries = nil
    assert_no_difference -> { @family.recurring_transactions.count } do
      queries = capture_sql_queries do
        @identifier.identify_recurring_patterns
      end
    end

    # One batched preload is fine; a query per claimed series is the N+1.
    rule_queries = queries.grep(/\ASELECT .*FROM "recurrence_rules"/)
    account_queries = queries.grep(/\ASELECT "accounts"\.\* FROM "accounts" WHERE "accounts"\."id"/)

    assert_operator rule_queries.size, :<=, 1, rule_queries.join(" | ")
    assert_operator account_queries.size, :<=, 1, account_queries.join(" | ")
    @family.recurring_transactions.where(name: names).each do |recurring|
      assert_equal 3, recurring.occurrence_count
    end
  end

  test "updates manual recurring variance without per-recurring entry lookups" do
    account = @family.accounts.first
    names = Array.new(4) { |index| "Manual Performance Subscription #{index}" }

    recurring_transactions = names.each_with_index.map do |name, index|
      create_name_pattern_entries(
        account: account,
        name: name,
        amount: 50 + index,
        day: 6
      )

      @family.recurring_transactions.create!(
        account: account,
        name: name,
        amount: 50 + index,
        currency: "USD",
        expected_day_of_month: 6,
        last_occurrence_date: 4.months.ago.to_date,
        next_expected_date: 1.month.from_now.to_date,
        occurrence_count: 1,
        status: "active",
        manual: true
      )
    end

    queries = nil
    assert_no_difference -> { @family.recurring_transactions.count } do
      queries = capture_sql_queries do
        @identifier.identify_recurring_patterns
      end
    end

    entry_lookup_queries = queries.grep(
      /FROM "entries".*AND "entries"\."name" = .*ORDER BY "entries"\."date" DESC/
    )

    assert_empty entry_lookup_queries
    recurring_transactions.each do |recurring|
      assert_equal 3, recurring.reload.occurrence_count
    end
  end

  test "updates manual recurring variance across 1 to 31 month boundary" do
    travel_to(Date.new(2026, 6, 7)) do
      account = @family.accounts.first
      name = "Boundary Performance Subscription"
      recurring = @family.recurring_transactions.create!(
        account: account,
        name: name,
        amount: 72,
        currency: "USD",
        expected_day_of_month: 1,
        last_occurrence_date: 3.months.ago.to_date,
        next_expected_date: 1.month.from_now.to_date,
        occurrence_count: 0,
        status: "active",
        manual: true
      )

      transaction = Transaction.create!(
        category: categories(:food_and_drink)
      )
      account.entries.create!(
        date: Date.new(2026, 5, 31),
        amount: 72,
        currency: "USD",
        name: name,
        entryable: transaction
      )

      assert_no_difference -> { @family.recurring_transactions.count } do
        @identifier.identify_recurring_patterns
      end

      recurring.reload
      assert_equal 1, recurring.occurrence_count
      assert_equal 72, recurring.expected_amount_min
      assert_equal Date.new(2026, 5, 31), recurring.last_occurrence_date
    end
  end

  test "updates manual recurring variance for expected end of month in February" do
    account = @family.accounts.first

    travel_to(Date.new(2026, 3, 7)) do
      name = "Non Leap Boundary Subscription"
      recurring = @family.recurring_transactions.create!(
        account: account,
        name: name,
        amount: 82,
        currency: "USD",
        expected_day_of_month: 31,
        last_occurrence_date: 3.months.ago.to_date,
        next_expected_date: 1.month.from_now.to_date,
        occurrence_count: 0,
        status: "active",
        manual: true
      )

      transaction = Transaction.create!(
        category: categories(:food_and_drink)
      )
      account.entries.create!(
        date: Date.new(2026, 2, 28),
        amount: 82,
        currency: "USD",
        name: name,
        entryable: transaction
      )

      @identifier.identify_recurring_patterns

      recurring.reload
      assert_equal 1, recurring.occurrence_count
      assert_equal Date.new(2026, 2, 28), recurring.last_occurrence_date
    end

    travel_to(Date.new(2024, 3, 7)) do
      name = "Leap Boundary Subscription"
      recurring = @family.recurring_transactions.create!(
        account: account,
        name: name,
        amount: 92,
        currency: "USD",
        expected_day_of_month: 31,
        last_occurrence_date: 3.months.ago.to_date,
        next_expected_date: 1.month.from_now.to_date,
        occurrence_count: 0,
        status: "active",
        manual: true
      )

      transaction = Transaction.create!(
        category: categories(:food_and_drink)
      )
      account.entries.create!(
        date: Date.new(2024, 2, 29),
        amount: 92,
        currency: "USD",
        name: name,
        entryable: transaction
      )

      @identifier.identify_recurring_patterns

      recurring.reload
      assert_equal 1, recurring.occurrence_count
      assert_equal Date.new(2024, 2, 29), recurring.last_occurrence_date
    end
  end

  # A weekly cadence lands on a weekday, not near one day of the month, so the
  # variance refresh must keep every weekly payment instead of only the ones
  # that happen to sit within two days of expected_day_of_month.
  test "updates manual weekly variance from every payment on the series' weekday" do
    travel_to(Date.new(2026, 6, 20)) do
      account = @family.accounts.first
      name = "Weekly Lawn Service"
      fridays = [ Date.new(2026, 5, 29), Date.new(2026, 6, 5), Date.new(2026, 6, 12), Date.new(2026, 6, 19) ]

      recurring = @family.recurring_transactions.create!(
        account: account,
        name: name,
        amount: 40,
        currency: "USD",
        expected_day_of_month: fridays.first.day,
        anchor_date: fridays.first,
        last_occurrence_date: fridays.first,
        next_expected_date: fridays.second,
        occurrence_count: 0,
        status: "active",
        manual: true
      )
      RecurringTransaction::FrequencyPreset.apply(recurring, preset: "weekly", weekday: 5)
      recurring.save!

      fridays.each do |date|
        account.entries.create!(
          date: date,
          amount: 40,
          currency: "USD",
          name: name,
          entryable: Transaction.create!(category: categories(:food_and_drink))
        )
      end

      assert_no_difference -> { @family.recurring_transactions.count } do
        @identifier.identify_recurring_patterns
      end

      recurring.reload
      assert_equal 4, recurring.occurrence_count,
        "every Friday payment counts, including the ones across the month boundary"
      assert_equal fridays.last, recurring.last_occurrence_date
    end
  end

  # The next-due bookkeeping and the regenerated occurrences must agree: when
  # detection observes a day shift, next_expected_date has to follow the new
  # day immediately, not one detection run later.
  test "a detected day shift moves next_expected_date onto the new day" do
    travel_to(Date.new(2026, 6, 20)) do
      account = @family.accounts.first
      name = "Shifted Gym Membership"
      recurring = @family.recurring_transactions.create!(
        account: account,
        name: name,
        amount: 55,
        currency: "USD",
        expected_day_of_month: 5,
        last_occurrence_date: Date.new(2026, 5, 5),
        next_expected_date: Date.new(2026, 7, 5),
        occurrence_count: 3,
        status: "active",
        manual: false
      )

      [ Date.new(2026, 4, 12), Date.new(2026, 5, 12), Date.new(2026, 6, 12) ].each do |date|
        account.entries.create!(
          date: date,
          amount: 55,
          currency: "USD",
          name: name,
          entryable: Transaction.create!(category: categories(:food_and_drink))
        )
      end

      @identifier.identify_recurring_patterns

      recurring.reload
      assert_equal 12, recurring.expected_day_of_month
      assert_equal 12, recurring.next_expected_date.day,
        "the persisted next due date must use the newly detected day"
    end
  end

  test "circular_distance calculates correct distance for days near month boundary" do
    # Test wrapping: day 31 to day 1 should be distance 1 (31 -> 1 is one day forward)
    distance = @identifier.send(:circular_distance, 31, 1)
    assert_equal 1, distance

    # Test wrapping: day 1 to day 31 should also be distance 1 (wraps backward)
    distance = @identifier.send(:circular_distance, 1, 31)
    assert_equal 1, distance

    # Test wrapping: day 30 to day 2 should be distance 3 (30->31->1->2 = 3 steps)
    distance = @identifier.send(:circular_distance, 30, 2)
    assert_equal 3, distance

    # Test non-wrapping: day 15 to day 10 should be distance 5
    distance = @identifier.send(:circular_distance, 15, 10)
    assert_equal 5, distance

    # Test same day: distance should be 0
    distance = @identifier.send(:circular_distance, 15, 15)
    assert_equal 0, distance
  end

  test "days_cluster_together returns true for days wrapping month boundary" do
    # Days 29, 30, 31, 1, 2 should cluster (circular distance)
    days = [ 29, 30, 31, 1, 2 ]
    assert @identifier.send(:days_cluster_together?, days), "Should cluster with circular distance"
  end

  test "days_cluster_together returns true for consecutive mid-month days" do
    days = [ 10, 11, 12, 13 ]
    assert @identifier.send(:days_cluster_together?, days)
  end

  test "days_cluster_together returns false for widely spread days" do
    days = [ 1, 15, 30 ]
    assert_not @identifier.send(:days_cluster_together?, days)
  end

  test "scattered days are not a recurring pattern, whatever their average" do
    # Charges on the 3rd, 10th and 16th averaged out under the old std-dev
    # gate; per-occurrence consistency rejects them.
    account = @family.accounts.first
    [ [ 0, 3 ], [ 1, 10 ], [ 2, 16 ] ].each do |months_ago, day|
      transaction = Transaction.create!(category: categories(:food_and_drink))
      account.entries.create!(
        date: months_ago.months.ago.beginning_of_month + (day - 1).days,
        amount: 30, currency: "USD", name: "SCATTERED CHARGES",
        entryable: transaction
      )
    end

    assert_no_difference -> { @family.recurring_transactions.count } do
      @identifier.identify_recurring_patterns
    end
  end

  test "short-month clamping still reads as the same day" do
    account = @family.accounts.first
    # A day-30 bill: Feb lands on the 28th, two away on the circle -- in.
    [ Date.new(2026, 1, 30), Date.new(2026, 2, 28), Date.new(2026, 3, 30) ].each do |date|
      transaction = Transaction.create!(category: categories(:food_and_drink))
      account.entries.create!(
        date: date, amount: 55, currency: "USD", name: "MONTH END BILL",
        entryable: transaction
      )
    end

    travel_to(Date.new(2026, 4, 10)) do
      assert_difference -> { @family.recurring_transactions.count }, 1 do
        @identifier.identify_recurring_patterns
      end
    end
  end

  test "a price change within tolerance stays one series" do
    account = @family.accounts.first
    recurring = @family.recurring_transactions.create!(
      account: account,
      name: "Fiber Internet",
      amount: 79.99,
      currency: "USD",
      expected_day_of_month: 5,
      last_occurrence_date: 4.months.ago.to_date,
      next_expected_date: 1.month.from_now.to_date,
      occurrence_count: 3,
      status: "active"
    )

    # Price crept to 81.99 (2.5%): same obligation, must not fork a new row.
    create_name_pattern_entries(account: account, name: "Fiber Internet", amount: 81.99, day: 5)

    assert_no_difference -> { @family.recurring_transactions.count } do
      @identifier.identify_recurring_patterns
    end

    recurring.reload
    assert_equal 79.99, recurring.amount, "amount updates are the price-change detector's call, not detection's"
    assert_equal 81.99, recurring.expected_amount_min
    assert_equal 81.99, recurring.expected_amount_max
  end

  test "new detections land as suggested and stamp dedup_scope when the identity is taken" do
    account = @family.accounts.first
    @family.recurring_transactions.create!(
      account: account,
      name: "STREAMCO",
      amount: 5.99,
      currency: "USD",
      expected_day_of_month: 8,
      last_occurrence_date: 4.months.ago.to_date,
      next_expected_date: 1.month.from_now.to_date,
      occurrence_count: 3,
      status: "active"
    )

    # A second, genuinely different tier: far outside tolerance of 5.99.
    create_name_pattern_entries(account: account, name: "STREAMCO", amount: 24.99, day: 21)

    assert_difference -> { @family.recurring_transactions.count }, 1 do
      @identifier.identify_recurring_patterns
    end

    created = @family.recurring_transactions.order(:created_at).last
    assert_equal "suggested", created.status
    assert_equal "24.99", created.dedup_scope
    assert_not created.manual?
  end

  test "detection never recreates a manual bill or a dismissed one" do
    account = @family.accounts.first

    manual = @family.recurring_transactions.create!(
      account: account,
      name: "Declared Rent",
      amount: 2150,
      currency: "USD",
      expected_day_of_month: 5,
      last_occurrence_date: 2.months.ago.to_date,
      next_expected_date: 1.month.from_now.to_date,
      occurrence_count: 1,
      status: "active",
      manual: true
    )
    create_name_pattern_entries(account: account, name: "Declared Rent", amount: 2150, day: 5)

    dismissed = @family.recurring_transactions.create!(
      account: account,
      name: "Not A Bill",
      amount: 12.50,
      currency: "USD",
      expected_day_of_month: 5,
      last_occurrence_date: 2.months.ago.to_date,
      next_expected_date: 1.month.from_now.to_date,
      occurrence_count: 3,
      status: "ended"
    )
    create_name_pattern_entries(account: account, name: "Not A Bill", amount: 12.50, day: 5)

    assert_no_difference -> { @family.recurring_transactions.count } do
      @identifier.identify_recurring_patterns
    end

    assert_equal "ended", dismissed.reload.status
    assert manual.reload.manual?
  end

  # The category is classified once when detection creates a series. Entries
  # categorised after that must still reach a bill that has none, without
  # overriding one that is already set.
  test "a detected series with no category takes its entries' category on a later run" do
    account = @family.accounts.first
    blank = create_detected_series(account: account, name: "Pet Cover", amount: 54.73, day: 5)
    create_name_pattern_entries(account: account, name: "Pet Cover", amount: 54.73, day: 5)

    assert_nil blank.category_id
    @identifier.identify_recurring_patterns

    assert_equal categories(:food_and_drink), blank.reload.category
  end

  test "a detected series keeps the category it already has" do
    account = @family.accounts.first
    chosen = create_detected_series(account: account, name: "Pet Cover", amount: 54.73, day: 5, category: categories(:one))
    create_name_pattern_entries(account: account, name: "Pet Cover", amount: 54.73, day: 5)

    @identifier.identify_recurring_patterns

    assert_equal 3, chosen.reload.occurrence_count, "detection must have claimed the series"
    assert_equal categories(:one), chosen.category
  end

  # The minority category sits at the newest entry of one series and the
  # oldest of the other, so taking either end instead of the most common
  # category fails one of them.
  test "mixed entry categories fill a blank detected series with the most common one" do
    account = @family.accounts.first
    newest_minority = create_detected_series(account: account, name: "Pet Cover", amount: 54.73, day: 5)
    oldest_minority = create_detected_series(account: account, name: "Pet Cover Plus", amount: 54.73, day: 5)
    create_name_pattern_entries(
      account: account, name: "Pet Cover", amount: 54.73, day: 5,
      entry_categories: [ categories(:food_and_drink), categories(:one), categories(:one) ]
    )
    create_name_pattern_entries(
      account: account, name: "Pet Cover Plus", amount: 54.73, day: 5,
      entry_categories: [ categories(:one), categories(:one), categories(:food_and_drink) ]
    )

    @identifier.identify_recurring_patterns

    assert_equal categories(:one), newest_minority.reload.category
    assert_equal categories(:one), oldest_minority.reload.category
  end

  # Manual rows are skipped by the claim loop and refreshed by the manual
  # variance pass instead, so the fill has to happen there too.
  test "a manual series with no category takes its matched entries' category" do
    account = @family.accounts.first
    blank = create_detected_series(account: account, name: "Declared Cover", amount: 54.73, day: 5, manual: true)
    create_name_pattern_entries(account: account, name: "Declared Cover", amount: 54.73, day: 5)

    @identifier.identify_recurring_patterns

    assert_equal categories(:food_and_drink), blank.reload.category
  end

  # The minority category sits at the newest entry of one series and the
  # oldest of the other, so taking either end instead of the most common
  # category fails one of them.
  test "mixed entry categories fill a blank manual series with the most common one" do
    account = @family.accounts.first
    newest_minority = create_detected_series(account: account, name: "Declared Cover", amount: 54.73, day: 5, manual: true)
    oldest_minority = create_detected_series(account: account, name: "Declared Cover Plus", amount: 54.73, day: 5, manual: true)
    create_name_pattern_entries(
      account: account, name: "Declared Cover", amount: 54.73, day: 5,
      entry_categories: [ categories(:food_and_drink), categories(:one), categories(:one) ]
    )
    create_name_pattern_entries(
      account: account, name: "Declared Cover Plus", amount: 54.73, day: 5,
      entry_categories: [ categories(:one), categories(:one), categories(:food_and_drink) ]
    )

    @identifier.identify_recurring_patterns

    assert_equal categories(:one), newest_minority.reload.category
    assert_equal categories(:one), oldest_minority.reload.category
  end

  test "a detected series restricted to its reference is not refreshed from name groups" do
    account = @family.accounts.first
    detected = create_detected_series(account: account, name: "Pet Cover", amount: 54.73, day: 5)
    detected.update!(bank_reference: "PET 123", reference_only: true)
    create_name_pattern_entries(account: account, name: "Pet Cover", amount: 54.73, day: 5)

    @identifier.identify_recurring_patterns

    assert_not_equal 3, detected.reload.occurrence_count, "the reference-only series must not be refreshed by name"
  end

  # No categorised entry means no category to take: the series stays blank and
  # the run still completes (an empty tally gives max_by nothing, not an error).
  test "uncategorised entries leave a blank series blank" do
    account = @family.accounts.first
    detected = create_detected_series(account: account, name: "Pet Cover", amount: 54.73, day: 5)
    manual = create_detected_series(account: account, name: "Declared Cover", amount: 54.73, day: 5, manual: true)
    create_name_pattern_entries(account: account, name: "Pet Cover", amount: 54.73, day: 5, entry_categories: [ nil ] * 3)
    create_name_pattern_entries(account: account, name: "Declared Cover", amount: 54.73, day: 5, entry_categories: [ nil ] * 3)

    @identifier.identify_recurring_patterns

    assert_equal 3, detected.reload.occurrence_count, "detection must have claimed the series"
    assert_equal 3, manual.reload.occurrence_count, "the manual pass must have matched the entries"
    assert_nil detected.category_id
    assert_nil manual.category_id
  end

  test "a manual series keeps the category it already has" do
    account = @family.accounts.first
    chosen = create_detected_series(account: account, name: "Declared Cover", amount: 54.73, day: 5, manual: true, category: categories(:one))
    create_name_pattern_entries(account: account, name: "Declared Cover", amount: 54.73, day: 5)

    @identifier.identify_recurring_patterns

    assert_equal 3, chosen.reload.occurrence_count, "the manual pass must have matched the entries"
    assert_equal categories(:one), chosen.category
  end

  # The identifier loads every series up front and writes much later. A
  # category the user saves in between must survive: the blank check is made
  # against the row at write time, not against the copy loaded at the start.
  test "a category chosen while detection runs is not overwritten" do
    account = @family.accounts.first
    detected = create_detected_series(account: account, name: "Pet Cover", amount: 54.73, day: 5)
    create_name_pattern_entries(account: account, name: "Pet Cover", amount: 54.73, day: 5)
    save_category_after_load(:preload_series_to_refresh, detected, categories(:one))

    @identifier.identify_recurring_patterns

    assert_equal 3, detected.reload.occurrence_count, "detection must have claimed the series"
    assert_equal categories(:one), detected.category
  end

  test "a category chosen while the manual pass runs is not overwritten" do
    account = @family.accounts.first
    manual = create_detected_series(account: account, name: "Declared Cover", amount: 54.73, day: 5, manual: true)
    create_name_pattern_entries(account: account, name: "Declared Cover", amount: 54.73, day: 5)
    save_category_after_load(:matching_entries_by_manual_recurring_id, manual, categories(:one))

    @identifier.identify_recurring_patterns

    assert_equal 3, manual.reload.occurrence_count, "the manual pass must have matched the entries"
    assert_equal categories(:one), manual.category
  end

  # A transaction's category_id carries no ownership check (the API passes it
  # through), and the fill writes with update_all, which skips the series'
  # category_belongs_to_family validation. Another family's category must not
  # reach a series through either pass.
  test "another family's category on the entries is not written to a blank series" do
    account = @family.accounts.first
    foreign = families(:empty).categories.create!(name: "Not Ours")
    detected = create_detected_series(account: account, name: "Pet Cover", amount: 54.73, day: 5)
    manual = create_detected_series(account: account, name: "Declared Cover", amount: 54.73, day: 5, manual: true)
    create_name_pattern_entries(account: account, name: "Pet Cover", amount: 54.73, day: 5, entry_categories: [ foreign ] * 3)
    create_name_pattern_entries(account: account, name: "Declared Cover", amount: 54.73, day: 5, entry_categories: [ foreign ] * 3)

    @identifier.identify_recurring_patterns

    assert_equal 3, detected.reload.occurrence_count, "detection must have claimed the series"
    assert_equal 3, manual.reload.occurrence_count, "the manual pass must have matched the entries"
    assert_nil detected.category_id
    assert_nil manual.category_id
  end

  test "a manual income series is never given a category" do
    account = @family.accounts.first
    paycheck = create_detected_series(account: account, name: "Acme Payroll", amount: -1840, day: 5, manual: true, bill_type: "income")
    create_name_pattern_entries(account: account, name: "Acme Payroll", amount: -1840, day: 5)

    @identifier.identify_recurring_patterns

    assert_equal 3, paycheck.reload.occurrence_count, "the manual pass must have matched the entries"
    assert_nil paycheck.category_id
  end

  test "a mirrored internal movement becomes one transfer series, not a bill and an income" do
    checking = @family.accounts.first
    card = @family.accounts.where.not(id: checking.id).find { |account| account.accountable_type != "Investment" }

    # The card payment drafts checking and lands on the card a day later:
    # two ordinary-looking patterns on two accounts, one internal movement.
    [ 0, 1, 2 ].each do |months_ago|
      checking.entries.create!(
        date: months_ago.months.ago.beginning_of_month + 4.days,
        amount: 963, currency: "USD", name: "Amex Payment",
        entryable: Transaction.new
      )
      card.entries.create!(
        date: months_ago.months.ago.beginning_of_month + 5.days,
        amount: -963, currency: "USD", name: "Amex Payment",
        entryable: Transaction.new
      )
    end

    @identifier.identify_recurring_patterns

    series = @family.recurring_transactions.reload
    assert_equal 1, series.count, "one internal movement must not become a bill AND an income row"
    transfer = series.first
    assert transfer.typed_transfer?
    assert_equal checking.id, transfer.account_id
    assert_equal card.id, transfer.destination_account_id
    assert_equal 963, transfer.amount
    assert transfer.suggested?
  end

  test "an inflow pattern with no mirrored outflow is still proposed as income" do
    savings = @family.accounts.where.not(id: @family.accounts.first.id)
      .find { |account| account.accountable_type != "Investment" }

    [ 0, 1, 2 ].each do |months_ago|
      savings.entries.create!(
        date: months_ago.months.ago.beginning_of_month + 4.days,
        amount: -200, currency: "USD", name: "Side Gig Payout",
        entryable: Transaction.new
      )
    end

    @identifier.identify_recurring_patterns

    series = @family.recurring_transactions.reload
    assert_equal 1, series.count
    assert series.first.typed_income?
    assert_nil series.first.destination_account_id
  end

  test "a series that lapsed once and demonstrably resumed still reads on its cadence" do
    account = @family.accounts.first

    # Monthly on day 1 for three months, a four-month lapse, then current
    # again for three: ten years of this shape was the diagnosed real case.
    [ 0, 1, 2, 6, 7, 8 ].each do |months_ago|
      account.entries.create!(
        date: months_ago.months.ago.beginning_of_month,
        amount: 45, currency: "USD", name: "Gym Membership",
        entryable: Transaction.new
      )
    end

    @identifier.identify_recurring_patterns

    series = @family.recurring_transactions.reload
    assert_equal 1, series.count, "a single lapse with resumption is a live series"
    assert series.first.typed_subscription?
    assert_equal 6, series.first.occurrence_count
  end

  test "a series whose gaps lapse more than once is still no cadence at all" do
    account = @family.accounts.first

    # Two separate dead stretches: resumed for two months, lapsed again, and
    # the years before that lapsed too. The first lapse is never followed by
    # enough in-band gaps, and the second disqualifies the run outright.
    [ 0, 1, 5, 6, 12 ].each do |months_ago|
      account.entries.create!(
        date: months_ago.months.ago.beginning_of_month,
        amount: 45, currency: "USD", name: "Podcast Donations",
        entryable: Transaction.new
      )
    end

    @identifier.identify_recurring_patterns

    assert_equal 0, @family.recurring_transactions.reload.count
  end

  private
    # Simulates a bill edit landing between the identifier's load of the
    # series and its write: once the named step (which runs after the load)
    # is reached, the row gets a category behind the loaded copy's back.
    def save_category_after_load(step, recurring, category)
      identifier = @identifier
      original = identifier.method(step)
      identifier.define_singleton_method(step) do |*args, **kwargs|
        RecurringTransaction.where(id: recurring.id).update_all(category_id: category.id)
        original.call(*args, **kwargs)
      end
    end

    def create_name_pattern_entries(account:, name:, amount:, day:, entry_categories: [ categories(:food_and_drink) ] * 3)
      [ 0, 1, 2 ].each do |months_ago|
        transaction = Transaction.create!(
          category: entry_categories[months_ago]
        )
        account.entries.create!(
          date: months_ago.months.ago.beginning_of_month + (day - 1).days,
          amount: amount,
          currency: "USD",
          name: name,
          entryable: transaction
        )
      end
    end

    def create_detected_series(account:, name:, amount:, day:, manual: false, category: nil, bill_type: "bill",
                               status: "active", matcher_hints: {})
      @family.recurring_transactions.create!(
        account: account,
        name: name,
        amount: amount,
        currency: "USD",
        expected_day_of_month: day,
        last_occurrence_date: 2.months.ago.to_date,
        next_expected_date: 1.month.from_now.to_date,
        occurrence_count: 1,
        status: status,
        bill_type: bill_type,
        category: category,
        manual: manual,
        matcher_hints: matcher_hints
      )
    end

    def capture_sql_queries
      queries = []
      callback = lambda do |_name, _started, _finished, _unique_id, payload|
        next if payload[:name].in?([ "SCHEMA", "TRANSACTION" ])

        queries << payload[:sql].squish
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        yield
      end

      queries
    end

    # `manual` is set at creation and no edit flips it, so a detected bill whose
    # due day the user corrected by hand was reverted by the next sync, which
    # also regenerated its future occurrences on the rejected day.
    test "detection leaves a hand-pinned schedule alone" do
      series = detected_monthly_series

      RecurringTransaction::FrequencyPreset.apply(series, preset: "monthly", day_of_month: 20)
      series.pin_schedule
      series.save!

      RecurringTransaction::Identifier.new(Family.find(@family.id)).identify_recurring_patterns
      series = RecurringTransaction.find(series.id)

      assert_equal 20, series.recurrence_rules.first.day_of_month,
        "the day the user set survives the next sync"
      assert_equal 20, series.expected_day_of_month,
        "and the series reports the day the user set, not the observed one"
    end

    # Negative control: without the pin, detection still corrects the due day to
    # the day the charges actually land on. Without this the guard above could
    # pass by simply switching the feature off.
    test "detection still tracks the observed day when nothing is pinned" do
      series = detected_monthly_series
      observed_day = series.expected_day_of_month

      RecurringTransaction::FrequencyPreset.apply(series, preset: "monthly", day_of_month: 20)
      series.save!
      assert_equal 20, RecurringTransaction.find(series.id).expected_day_of_month

      RecurringTransaction::Identifier.new(Family.find(@family.id)).identify_recurring_patterns
      series = RecurringTransaction.find(series.id)

      assert_not series.schedule_pinned?
      assert_equal observed_day, series.expected_day_of_month,
        "an unpinned series is still corrected to the day its charges land on"
    end

  private
    # Three same-day charges inside the detection window: the smallest thing
    # the Identifier will turn into a monthly series.
    def detected_monthly_series
      account = @family.accounts.first
      anchor = Date.current.beginning_of_month + 8

      3.times do |i|
        account.entries.create!(
          date: anchor - i.months,
          amount: 45.00, currency: "USD", name: "City Water",
          entryable: Transaction.create!(category: categories(:food_and_drink))
        )
      end

      RecurringTransaction::Identifier.new(@family).identify_recurring_patterns
      @family.recurring_transactions.find_by(name: "City Water").tap do |series|
        raise "fixture did not produce a detected series" if series.nil?
        raise "fixture produced a manual series" if series.manual?
      end
    end

    def create_entries_on(dates, account:, name:, amount:, notes: nil)
      dates.each do |date|
        account.entries.create!(
          date: date,
          amount: amount,
          currency: "USD",
          name: name,
          notes: notes,
          entryable: Transaction.create!(category: categories(:food_and_drink))
        )
      end
    end

    # -- Recognition reach: cadences beyond the plain month ---

    test "recognizes a weekly cadence and schedules the series weekly" do
      travel_to(Date.new(2026, 6, 20)) do
        account = @family.accounts.first
        fridays = [ Date.new(2026, 5, 29), Date.new(2026, 6, 5), Date.new(2026, 6, 12), Date.new(2026, 6, 19) ]
        create_entries_on(fridays, account: account, name: "Weekly Lawn Service", amount: 40)

        assert_difference -> { @family.recurring_transactions.count }, 1 do
          @identifier.identify_recurring_patterns
        end

        series = @family.recurring_transactions.find_by(name: "Weekly Lawn Service")
        assert series.suggested?
        rule = series.recurrence_rules.first
        assert_equal "weekly", rule.frequency
        assert_equal 1, rule.interval
        assert_equal 5, rule.weekday, "the series must anchor on Friday, not on a day of the month"
        assert_equal Date.new(2026, 6, 26), series.next_expected_date
      end
    end

    test "recognizes a biweekly cadence and schedules every other week" do
      travel_to(Date.new(2026, 6, 20)) do
        account = @family.accounts.first
        paydates = [ Date.new(2026, 5, 1), Date.new(2026, 5, 15), Date.new(2026, 5, 29), Date.new(2026, 6, 12) ]
        create_entries_on(paydates, account: account, name: "Cleaning Service", amount: 61.05)

        assert_difference -> { @family.recurring_transactions.count }, 1 do
          @identifier.identify_recurring_patterns
        end

        series = @family.recurring_transactions.find_by(name: "Cleaning Service")
        rule = series.recurrence_rules.first
        assert_equal "weekly", rule.frequency
        assert_equal 2, rule.interval, "biweekly cadence means every other week"
        assert_equal Date.new(2026, 6, 26), series.next_expected_date
      end
    end

    test "recognizes a quarterly cadence from three months of silence between charges" do
      travel_to(Date.new(2026, 10, 25)) do
        account = @family.accounts.first
        quarters = [ Date.new(2026, 1, 15), Date.new(2026, 4, 15), Date.new(2026, 7, 15), Date.new(2026, 10, 15) ]
        create_entries_on(quarters, account: account, name: "Quarterly Dues", amount: 250)

        assert_difference -> { @family.recurring_transactions.count }, 1 do
          @identifier.identify_recurring_patterns
        end

        series = @family.recurring_transactions.find_by(name: "Quarterly Dues")
        rule = series.recurrence_rules.first
        assert_equal "monthly", rule.frequency
        assert_equal 3, rule.interval, "quarterly cadence means every third month"
        assert_equal Date.new(2027, 1, 15), series.next_expected_date
      end
    end

    test "recognizes an annual cadence from two year-anniversary charges" do
      travel_to(Date.new(2026, 9, 25)) do
        account = @family.accounts.first
        create_entries_on([ Date.new(2025, 9, 1), Date.new(2026, 9, 1) ],
                          account: account, name: "Annual Membership RENEWAL", amount: 120)

        assert_difference -> { @family.recurring_transactions.count }, 1 do
          @identifier.identify_recurring_patterns
        end

        series = @family.recurring_transactions.find_by(name: "Annual Membership RENEWAL")
        rule = series.recurrence_rules.first
        assert_equal "yearly", rule.frequency
        assert_equal 9, rule.month_of_year
        assert_equal 1, rule.day_of_month
        assert_equal Date.new(2027, 9, 1), series.next_expected_date
      end
    end

    test "two charges seasons apart are left alone" do
      travel_to(Date.new(2026, 9, 25)) do
        account = @family.accounts.first
        create_entries_on([ Date.new(2026, 2, 1), Date.new(2026, 9, 1) ],
                          account: account, name: "Seasonal Rent Installment", amount: 800)

        assert_no_difference -> { @family.recurring_transactions.count } do
          @identifier.identify_recurring_patterns
        end
      end
    end

    test "a monthly charge interrupted once still reads as monthly" do
      travel_to(Date.new(2026, 6, 20)) do
        account = @family.accounts.first
        create_entries_on(
          [ Date.new(2026, 2, 15), Date.new(2026, 3, 15), Date.new(2026, 5, 15), Date.new(2026, 6, 15) ],
          account: account, name: "Streaming Co", amount: 9.99
        )

        assert_difference -> { @family.recurring_transactions.count }, 1 do
          @identifier.identify_recurring_patterns
        end

        series = @family.recurring_transactions.find_by(name: "Streaming Co")
        assert series.suggested?
        assert_equal 15, series.expected_day_of_month, "an interrupted month must not bleach the series to a gap cadence"
        assert_equal Date.new(2026, 7, 15), series.next_expected_date
      end
    end

    test "a clear price rise is absorbed into the detected series it replaced" do
      account = @family.accounts.first

      # Detection first discovers the old price as a suggestion.
      travel_to(Date.new(2026, 5, 10)) do
        create_entries_on(
          [ Date.new(2026, 2, 6), Date.new(2026, 3, 6), Date.new(2026, 4, 6) ],
          account: account, name: "Streaming Co", amount: 9.99
        )
        assert_difference -> { @family.recurring_transactions.count }, 1 do
          @identifier.identify_recurring_patterns
        end
      end

      series = @family.recurring_transactions.find_by(name: "Streaming Co")
      assert series.suggested?

      # The price clearly rises and the old cluster goes quiet: one obligation,
      # one month-anchored schedule, a new amount -- not a second series.
      travel_to(Date.new(2026, 6, 20)) do
        create_entries_on(
          [ Date.new(2026, 4, 7), Date.new(2026, 5, 7), Date.new(2026, 6, 7) ],
          account: account, name: "Streaming Co", amount: 12.99
        )
        assert_no_difference -> { @family.recurring_transactions.count },
          "absorbing a price rise must not fork a suggestion" do
          @identifier.identify_recurring_patterns
        end

        series.reload
        assert series.suggested?
        assert_equal 12.99, series.amount
        assert_empty series.recurring_price_changes, "an unaccepted series has nothing to record a change against yet"
        assert_equal Date.new(2026, 6, 7), series.last_occurrence_date
        assert_equal Date.new(2026, 7, 7), series.next_expected_date
      end
    end

    test "absorbing a price rise records it against an accepted series" do
      account = @family.accounts.first
      series = @family.recurring_transactions.create!(
        account: account,
        name: "Streaming Co",
        amount: 9.99,
        currency: "USD",
        expected_day_of_month: 7,
        last_occurrence_date: Date.new(2026, 4, 7),
        next_expected_date: Date.new(2026, 5, 7),
        occurrence_count: 3,
        status: "active",
        manual: false,
        bill_type: "subscription"
      )

      travel_to(Date.new(2026, 6, 20)) do
        create_entries_on(
          [ Date.new(2026, 4, 9), Date.new(2026, 5, 8), Date.new(2026, 6, 9) ],
          account: account, name: "Streaming Co", amount: 12.99
        )

        assert_no_difference -> { @family.recurring_transactions.count } do
          @identifier.identify_recurring_patterns
        end

        series.reload
        assert series.active?
        assert_equal 12.99, series.amount
        assert_equal Date.new(2026, 6, 9), series.last_occurrence_date
        assert_equal Date.new(2026, 7, 9), series.next_expected_date
        price_change = series.recurring_price_changes.sole
        assert_equal 12.99, price_change.new_amount
        assert_equal 9.99, price_change.previous_amount
        assert_equal Date.new(2026, 4, 9), price_change.effective_on
      end
    end

    # --- Recognition hardening: real-life posting drift and raw labels ---

    test "recognizes the diagnosed drift-heavy monthly series as one suggestion" do
      account = @family.accounts.first
      dates = [
        Date.new(2025, 5, 30), Date.new(2025, 7, 2), Date.new(2025, 8, 1),
        Date.new(2025, 9, 1), Date.new(2025, 10, 2), Date.new(2025, 11, 1),
        Date.new(2025, 12, 2),
        # January skipped entirely: one missed month inside an otherwise
        # monthly run (the 61-day gap stays inside the monthly skip bound).
        Date.new(2026, 2, 1),
        Date.new(2026, 3, 4), Date.new(2026, 4, 3), Date.new(2026, 5, 5)
      ]
      amounts = [ 14.99, 15.10, 14.97, 15.20, 14.95, 15.30, 15.05, 14.90, 15.22, 15.12, 15.02 ]
      dates.each_with_index do |date, i|
        account.entries.create!(
          date: date, amount: amounts[i], currency: "USD", name: "STREAMING CO",
          entryable: Transaction.create!(category: categories(:food_and_drink))
        )
      end

      # 11 occurrences, ~31-day gaps (median), day-of-month spread 5, one
      # missed month, amounts in band: the exact shape the strict 2-day
      # monthly window rejected wholesale. The day-of-month values cluster
      # around 1-5 across the month-end wrap (30th vs. 3rd is 3-4 days on
      # the circular calendar -- weeks around month end, not scattered).
      assert_difference -> { @family.recurring_transactions.count }, 1 do
        travel_to(Date.new(2026, 6, 10)) { @identifier.identify_recurring_patterns }
      end

      series = @family.recurring_transactions.sole
      assert series.suggested?, "detection must not auto-activate the series"
      assert_includes 1..5, series.expected_day_of_month
      assert_equal 11, series.occurrence_count
      assert_equal Date.new(2026, 5, 5), series.last_occurrence_date
      assert_in_delta 14.9, series.expected_amount_avg, 0.6
      assert_operator series.expected_amount_max - series.expected_amount_min, :<=, 0.5,
        "a 1-2% amount drift stays one cluster"
    end

    test "recognizes a weekend-shifted monthly charge due Saturday posted Tuesday" do
      account = @family.accounts.first
      # Due on the last Saturday of each month; posts the following Tuesday
      # when the bank pushes weekend due dates into the next business day.
      # The strict 2-day window rejected the Sat→Tue shift (+4 on the circle
      # across the month-end wrap), the detection window accepts it.
      create_entries_on(
        [ Date.new(2025, 12, 2), Date.new(2025, 12, 30), Date.new(2026, 2, 3), Date.new(2026, 3, 3) ],
        account: account, name: "Car Insurance Co", amount: 88.00
      )

      assert_difference -> { @family.recurring_transactions.count }, 1 do
        travel_to(Date.new(2026, 3, 20)) { @identifier.identify_recurring_patterns }
      end

      series = @family.recurring_transactions.sole
      assert series.suggested?
      assert_includes [ 1, 2, 3, 30 ], series.expected_day_of_month,
        "day must land near the 2-3 of the month it was due near month end, not mid-month"
    end

    test "raw Spotify labels with tokens and TERMI[N]A suffixes cluster as one series" do
      account = @family.accounts.first
      labels = [
        "SPOTIFY NV TECHN BR0372 14,99 EUR CNF 4711/TERMINA A",
        "SPOTIFY NV TECHN BR0372 14,99 EUR CNF 4712/TERMINA B",
        "SPOTIFY NV TECHN BR0372 15,05 EUR CNF 0912/TERMINA B",
        "Spotify NV TECHN BR0372 14,99 EUR CNF 3390/TERMINA A"
      ]
      dates = [ Date.new(2026, 1, 5), Date.new(2026, 2, 5), Date.new(2026, 3, 5), Date.new(2026, 4, 5) ]
      labels.each_with_index do |label, i|
        account.entries.create!(
          date: dates[i], amount: 14.99, currency: "EUR", name: label,
          entryable: Transaction.create!(category: categories(:food_and_drink))
        )
      end

      assert_difference -> { @family.recurring_transactions.count }, 1 do
        travel_to(Date.new(2026, 4, 20)) { @identifier.identify_recurring_patterns }
      end

      series = @family.recurring_transactions.sole
      assert series.suggested?
      assert_equal 4, series.occurrence_count
      # The suggestion names the payee from the raw label, not from the
      # clustering key: the most recent occurrence's label.
      assert_equal "Spotify NV TECHN BR0372 14,99 EUR CNF 3390/TERMINA A", series.name
    end

    test "PayPal masks and a last-four number never split the Apple subscription" do
      account = @family.accounts.first
      labels = [
        "PAYPAL *APPLE 1234",
        "PAYPAL *APPLE 7301",
        "PAYPAL *APPLE 4321",
        "PAYPAL *APPLE x1234"
      ]
      dates = [ Date.new(2026, 1, 8), Date.new(2026, 2, 8), Date.new(2026, 3, 8), Date.new(2026, 4, 8) ]
      labels.each_with_index do |label, i|
        account.entries.create!(
          date: dates[i], amount: 3.99, currency: "USD", name: label,
          entryable: Transaction.create!(category: categories(:food_and_drink))
        )
      end

      assert_difference -> { @family.recurring_transactions.count }, 1 do
        travel_to(Date.new(2026, 4, 20)) { @identifier.identify_recurring_patterns }
      end

      assert_equal 1, @family.recurring_transactions.count
      assert @family.recurring_transactions.sole.suggested?
    end

    test "reference tokens in two label spellings still cluster with NetFlix" do
      account = @family.accounts.first
      labels = [
        "NETFLIX INC REF 8823912",
        "NETFLIX INC REFERENCE 993218",
        "NETFLIX INC Ref #0013332881"
      ]
      dates = [ Date.new(2026, 1, 12), Date.new(2026, 2, 12), Date.new(2026, 3, 12) ]
      labels.each_with_index do |label, i|
        account.entries.create!(
          date: dates[i], amount: 17.99, currency: "USD", name: label,
          entryable: Transaction.create!(category: categories(:food_and_drink))
        )
      end

      assert_difference -> { @family.recurring_transactions.count }, 1 do
        travel_to(Date.new(2026, 3, 20)) { @identifier.identify_recurring_patterns }
      end

      assert_equal 1, @family.recurring_transactions.count
    end

    test "a usage-billed phone plan reads as one series despite amounts past the 7.5% band" do
      account = @family.accounts.first
      dates = [ Date.new(2026, 1, 3), Date.new(2026, 2, 3), Date.new(2026, 3, 3),
               Date.new(2026, 4, 3), Date.new(2026, 5, 3), Date.new(2026, 6, 3) ]
      amounts = [ 45.88, 52.34, 61.70, 48.29, 55.67, 68.99 ]

      dates.each_with_index do |date, i|
        account.entries.create!(
          date: date, amount: amounts[i], currency: "USD", name: "T-Mobile Unlimited",
          entryable: Transaction.create!(category: categories(:food_and_drink))
        )
      end

      # Tight days, monthly cadence, six charges: the exact usage-billed shape
      # the strict amount bands split in singleton clusters.
      assert_difference -> { @family.recurring_transactions.count }, 1 do
        travel_to(Date.new(2026, 6, 20)) { @identifier.identify_recurring_patterns }
      end

      series = @family.recurring_transactions.sole
      assert series.suggested?
      # The usage spike in June splits off its own amount heap: the surviving
      # band carries the first five charges, the suggestion prices the series
      # on what the band saw.
      assert_equal 5, series.occurrence_count
      assert_equal 45.88, series.expected_amount_min
      assert_equal 61.70, series.expected_amount_max
      assert_equal 55.67, series.amount, "the newest in-band charge is the price carried"
    end

    test "a usage-billed series with no fresh group charge stays dead" do
      account = @family.accounts.first
      dates = [ Date.new(2026, 1, 3), Date.new(2026, 2, 3), Date.new(2026, 3, 3),
               Date.new(2026, 4, 3), Date.new(2026, 5, 3) ]
      amounts = [ 45.88, 52.34, 61.70, 48.29, 55.67 ]

      dates.each_with_index do |date, i|
        account.entries.create!(
          date: date, amount: amounts[i], currency: "USD", name: "T-Mobile Unlimited",
          entryable: Transaction.create!(category: categories(:food_and_drink))
        )
      end

      # The whole group went quiet after May 3: 48 days before the travel
      # date. Liveness anchored on the group's own newest charge still
      # rejects it -- the liveness floor follows the money, not the gate.
      assert_no_difference -> { @family.recurring_transactions.count } do
        travel_to(Date.new(2026, 6, 20)) { @identifier.identify_recurring_patterns }
      end
    end

    test "cluster_label removes noise tokens and keyed Unicode without an LLM" do
      keys = [
        "SPOTIFY NV TECHN BR0372 14,99 EUR CNF 4711/TERMINA A",
        "Spotify NV TECHN BR0372  14,99 EUR CNF 4712/TERMINA B",
        "Spotify NV TECHN BR0372 14,99 EUR CNF 4713/\"TERMINA A"
      ].map { |label| @identifier.send(:cluster_label, label, on: Date.new(2026, 1, 5)) }

      assert_operator keys.uniq.size, :==, 1, "noise-only label differences must collapse to one key"
      assert_equal "spotify nv techn br0372 /", keys.first

      # Sanity: clean labels round-trip through the map without damage.
      assert_equal("city water", @identifier.send(:cluster_label, "City Water"))
    end

    test "detection day tolerance widens only with cadence evidence and never for weekly series" do
      # A strictly weekly series decides by weekday long before month-anchored
      # day checks vote -- the widened window can only be applied by a
      # cadence branch the gaps themselves already chose.
      weekly = @identifier.send(:detection_day_tolerance, :weekly, [ 7, 7, 7 ])
      assert_equal RecurringTransaction::Schedule::DAY_MATCH_TOLERANCE, weekly

      monthly_core = @identifier.send(:detection_day_tolerance, :monthly, [ 30, 31, 33, 34, 29 ])
      assert_equal RecurringTransaction::Identifier::DETECTION_DAY_TOLERANCE, monthly_core

      # A burst of same-week purchases whose median gap is not monthly-band
      # keeps the strict window: a weekly run can never be loosed into one.
      burst = @identifier.send(:detection_day_tolerance, :monthly, [ 7, 28, 7, 7 ])
      assert_equal RecurringTransaction::Schedule::DAY_MATCH_TOLERANCE, burst
    end

    test "one-off purchases still never read as a subscription" do
      account = @family.accounts.first
      # Days wide apart, gaps far outside every cadence band.
      create_entries_on(
        [ Date.new(2026, 1, 5), Date.new(2026, 2, 20), Date.new(2026, 4, 1) ],
        account: account, name: "BIG GADGET STORE", amount: 199.99
      )

      assert_no_difference -> { @family.recurring_transactions.count } do
        travel_to(Date.new(2026, 4, 10)) { @identifier.identify_recurring_patterns }
      end

      assert_empty @identifier.candidate_patterns(sign: :outflow)
    end

    test "a same-month double purchase with another month's stray charge is rejected" do
      account = @family.accounts.first
      # Two purchases a couple of days apart inside one month, then one
      # month later: gaps (2 days, 72 days) hit no cadence core band and the
      # stray day is outside every widened window.
      create_entries_on(
        [ Date.new(2026, 1, 5), Date.new(2026, 1, 7), Date.new(2026, 3, 20) ],
        account: account, name: "REPEAT SIXTEEN", amount: 16.00
      )

      assert_no_difference -> { @family.recurring_transactions.count } do
        travel_to(Date.new(2026, 4, 10)) { @identifier.identify_recurring_patterns }
      end

      assert_empty @identifier.candidate_patterns(sign: :outflow, min_occurrences: 2)
    end

    # -- Aggregator-routed charges: the Verwendungszweck carries the identity ---
    # Bank rows still carrying the rail's name -- every pre-extraction import's
    # shape -- group and present as the payee their structured remittance
    # names, without waiting for a provider re-sync to rewrite the rows.
    test "a PayPal-routed subscription groups and names by the remittance payee" do
      account = @family.accounts.first
      create_entries_on(
        [ Date.new(2026, 1, 10), Date.new(2026, 2, 10), Date.new(2026, 3, 10) ],
        account: account, name: "PayPal (Europe) S.a.r.l. et Cie, S.C.A.",
        amount: 9.99, notes: "PP.4843.PP . SPOTIFY, Ihr Einkauf bei SPOTIFY"
      )

      assert_difference -> { @family.recurring_transactions.count }, 1 do
        travel_to(Date.new(2026, 3, 20)) { @identifier.identify_recurring_patterns }
      end

      series = @family.recurring_transactions.sole
      assert series.suggested?
      assert_equal "SPOTIFY", series.name
      assert series.typed_subscription?
    end

    test "an aggregator name without a structured remittance presents the rail as before" do
      account = @family.accounts.first
      create_entries_on(
        [ Date.new(2026, 1, 10), Date.new(2026, 2, 10), Date.new(2026, 3, 10) ],
        account: account, name: "PayPal (Europe) S.a.r.l. et Cie, S.C.A.",
        amount: 9.99, notes: "Ihr Einkauf bei einem Fachhandel"
      )

      assert_difference -> { @family.recurring_transactions.count }, 1 do
        travel_to(Date.new(2026, 3, 20)) { @identifier.identify_recurring_patterns }
      end

      # Free POS text never names a payee: the rail stays the label, exactly
      # as it was before the remittance was read.
      assert_equal "PayPal (Europe) S.a.r.l. et Cie, S.C.A.", @family.recurring_transactions.sole.name
    end

    test "a rail-named detection suggestion heals into the payee name and current type" do
      account = @family.accounts.first
      stale = create_detected_series(
        account: account, name: "PayPal (Europe) S.a.r.l. et Cie, S.C.A.",
        amount: 9.99, day: 10, status: "suggested", bill_type: "bill",
        matcher_hints: { "detected_name" => "PayPal (Europe) S.a.r.l. et Cie, S.C.A." }
      )
      create_entries_on(
        [ Date.new(2026, 1, 10), Date.new(2026, 2, 10), Date.new(2026, 3, 10) ],
        account: account, name: "PayPal (Europe) S.a.r.l. et Cie, S.C.A.",
        amount: 9.99, notes: "PP.4843.PP . SPOTIFY, Ihr Einkauf bei SPOTIFY"
      )

      # The claim reaches the stale row through the rail's label (its own
      # identity), so nothing new is created and the suggestion is retyped
      # and renamed under what it actually is.
      assert_no_difference -> { @family.recurring_transactions.count } do
        travel_to(Date.new(2026, 3, 20)) { @identifier.identify_recurring_patterns }
      end

      stale.reload
      assert stale.suggested?
      assert_equal "SPOTIFY", stale.name
      assert_equal "SPOTIFY", stale.matcher_name
      assert stale.typed_subscription?
    end

    test "a suggestion whose type the user set keeps it against detection's retyping" do
      account = @family.accounts.first
      pinned = create_detected_series(
        account: account, name: "PayPal (Europe) S.a.r.l. et Cie, S.C.A.",
        amount: 9.99, day: 10, status: "suggested", bill_type: "bill",
        matcher_hints: {
          "detected_name" => "PayPal (Europe) S.a.r.l. et Cie, S.C.A.",
          "bill_type_pinned" => true
        }
      )
      create_entries_on(
        [ Date.new(2026, 1, 10), Date.new(2026, 2, 10), Date.new(2026, 3, 10) ],
        account: account, name: "PayPal (Europe) S.a.r.l. et Cie, S.C.A.",
        amount: 9.99, notes: "PP.4843.PP . SPOTIFY, Ihr Einkauf bei SPOTIFY"
      )

      assert_no_difference -> { @family.recurring_transactions.count } do
        travel_to(Date.new(2026, 3, 20)) { @identifier.identify_recurring_patterns }
      end

      pinned.reload
      assert pinned.typed_bill?, "the user's own type is a declaration detection must respect"
    end
end
