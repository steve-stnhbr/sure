require "test_helper"

class RecurringTransaction::SubscriptionAnalysisTest < ActiveSupport::TestCase
  Analysis = RecurringTransaction::SubscriptionAnalysis

  def setup
    @family = families(:dylan_family)
    @account = accounts(:depository)
    @family.recurring_transactions.destroy_all
    ExchangeRate.destroy_all
  end

  test "an empty family yields an empty, say-nothing analysis" do
    analysis = Analysis.new(@family, [])

    assert_equal 0, analysis.count
    assert_nil analysis.monthly
    assert_nil analysis.annual
    assert_nil analysis.biggest
    assert_nil analysis.stale_savings
    assert_equal [], analysis.top
    assert_equal [], analysis.price_rises
    assert_equal [], analysis.stale
    assert_not analysis.anything?
  end

  test "totals convert each subscription into the family currency and annualize it" do
    ExchangeRate.create!(from_currency: "EUR", to_currency: "USD",
                         date: 2.days.ago.to_date, rate: 1.1)
    create_subscription(name: "Netflix", amount: 15)
    create_subscription(name: "Spotify", amount: 10, currency: "EUR")

    analysis = Analysis.new(@family, @family.recurring_transactions.to_a)

    assert_equal 2, analysis.count
    # 15 plus 10 at 1.1 to the dollar; annualized is the year the same rate holds.
    assert_in_delta 26, analysis.monthly.amount, 0.001
    assert_in_delta 312, analysis.annual.amount, 0.001
    assert_equal 0, analysis.unconvertible
  end

  # Weekly at 3 per week means more than 3 per month: the analysis prices each
  # series at its own cadence via its monthly equivalent, and annualizes that.
  test "a weekly series is annualized from its monthly equivalent" do
    weekly = create_subscription(name: "Weekly gym", amount: 3)
    weekly.recurrence_rules.create!(frequency: "weekly", interval: 1, weekday: Date.current.wday)
    weekly.recurring_occurrences.destroy_all
    RecurringTransaction::OccurrenceGenerator.new(weekly.reload).generate!

    analysis = Analysis.new(@family, [ weekly.reload ])

    assert_in_delta weekly.monthly_equivalent_amount.amount, analysis.biggest.monthly.amount, 0.001
    assert_in_delta weekly.monthly_equivalent_amount.amount * 12, analysis.biggest.annual.amount, 0.001
  end

  # The same trade-off the rollup makes: a series with no rate into the family
  # currency still counts, and the totals agree about what was left out.
  test "a series whose currency cannot convert stays countable and out of the sums" do
    create_subscription(name: "Netflix", amount: 15)
    create_subscription(name: "Verträge", amount: 10, currency: "EUR")

    analysis = Analysis.new(@family, @family.recurring_transactions.to_a)

    assert_equal 2, analysis.count
    assert_equal 1, analysis.unconvertible
    assert_in_delta 15, analysis.monthly.amount, 0.001
    assert_equal 1, analysis.top.size
    assert_equal "Netflix", analysis.biggest.series.name
  end

  # A paused series is not money leaving the house on schedule, so the
  # analysis does not count it as cost -- the rollup already made that call.
  test "paused subscriptions do not count as cost" do
    create_subscription(name: "Broken gym", amount: 15, status: "paused")

    analysis = Analysis.new(@family, @family.recurring_transactions.to_a)

    assert_equal 0, analysis.count
    assert_nil analysis.monthly
    assert_equal [], analysis.stale
  end

  test "the top list ranks by annualized cost, biggest first, first five" do
    %w[N1 N2 N3 N4 N5 N6].each { |name| create_subscription(name: name, amount: name.delete("N").to_i) }

    analysis = Analysis.new(@family, @family.recurring_transactions.to_a)

    assert_equal %w[N6 N5 N4 N3 N2], analysis.top.map { |row| row.series.name }
    assert_in_delta 72, analysis.biggest.annual.amount, 0.001
    assert_in_delta 6, analysis.biggest.monthly.amount, 0.001
  end

  # One row per series, newest change first: a series that rose twice this
  # year is still one thing to cancel, and what the row says is the latest.
  test "the price-rise list names the latest rise on each series inside the window" do
    raised_twice = create_subscription(name: "STREAMFLIX", amount: 27.99)
    raised_twice.recurring_price_changes.create!(effective_on: 40.days.ago.to_date,
      previous_amount: 19.99, new_amount: 24.99, currency: "USD", source: "detected")
    raised_twice.recurring_price_changes.create!(effective_on: 5.days.ago.to_date,
      previous_amount: 24.99, new_amount: 27.99, currency: "USD", source: "detected")
    lowered = create_subscription(name: "PRIMETIME", amount: 8.99)
    lowered.recurring_price_changes.create!(effective_on: 10.days.ago.to_date,
      previous_amount: 11.99, new_amount: 8.99, currency: "USD", source: "detected")
    before_window = create_subscription(name: "OLDBOX", amount: 30)
    before_window.recurring_price_changes.create!(effective_on: 2.years.ago.to_date,
      previous_amount: 28, new_amount: 30, currency: "USD", source: "detected")
    ended = create_subscription(name: "GONE", amount: 12, status: "ended")
    ended.recurring_price_changes.create!(effective_on: 10.days.ago.to_date,
      previous_amount: 10, new_amount: 12, currency: "USD", source: "detected")

    analysis = Analysis.new(@family, @family.recurring_transactions.to_a)

    assert_equal %w[STREAMFLIX], analysis.price_rises.map { |row| row.series.name }
    rise = analysis.price_rises.first
    assert_in_delta 3, rise.delta.amount, 0.001
    assert_equal 12, rise.percent
    assert_in_delta 3, rise.native_delta.amount, 0.001
  end

  # A price rise in another currency localizes into the family currency when
  # a rate exists; the native delta keeps the series' own words otherwise.
  test "the rise's delta localizes into the family currency when it can" do
    ExchangeRate.create!(from_currency: "EUR", to_currency: "USD",
                         date: 2.days.ago.to_date, rate: 1.1)
    raised = create_subscription(name: "KANZELES", amount: 12, currency: "EUR")
    raised.recurring_price_changes.create!(effective_on: 10.days.ago.to_date,
      previous_amount: 10, new_amount: 12, currency: "EUR", source: "detected")

    rise = Analysis.new(@family, [ raised ]).price_rises.first

    assert_in_delta 2.2, rise.delta.amount.to_f, 0.001
    assert_in_delta 2.0, rise.native_delta.amount.to_f, 0.001
  end

  test "a rise whose currency cannot convert keeps its native delta and stays listed" do
    raised = create_subscription(name: "ANOMALIE", amount: 12, currency: "EUR")
    raised.recurring_price_changes.create!(effective_on: 10.days.ago.to_date,
      previous_amount: 10, new_amount: 12, currency: "EUR", source: "detected")

    rise = Analysis.new(@family, [ raised ]).price_rises.first

    assert_nil rise.delta
    assert_in_delta 2.0, rise.native_delta.amount.to_f, 0.001
  end

  # The staleness window is the advisory's question (90 days), and the rows
  # carry what cancelling each would save, biggest first.
  test "the staleness list follows the advisory window and ranks by potential saving" do
    stale_gym = create_subscription(name: "GHOST GYM", amount: 30)
    stale_app = create_subscription(name: "CHEAP HEADS", amount: 2)
    paid = create_subscription(name: "PRIMETIME", amount: 14.99)
    occurrence = paid.recurring_occurrences.create!(
      family: @family, original_due_on: 40.days.ago.to_date, due_on: 40.days.ago.to_date, currency: "USD"
    )
    RecurringTransaction::Allocator.new(occurrence).allocate!(amount: 14.99)

    advisory = RecurringTransaction::SubscriptionAdvisory.new(@family, users(:family_admin))
    analysis = Analysis.new(@family, @family.recurring_transactions.to_a,
                            stale_series_ids: advisory.stale_series_ids)

    assert_equal [ "GHOST GYM", "CHEAP HEADS" ], analysis.stale.map { |row| row.series.name }
    assert_in_delta 32, analysis.stale_savings.amount.to_f, 0.001
  end

  private
    def create_subscription(name:, amount:, currency: "USD", status: "active")
      @family.recurring_transactions.create!(
        account: @account, name: name, amount: amount, currency: currency,
        bill_type: "subscription", status: status, manual: true,
        dedup_scope: name, expected_day_of_month: Date.current.day,
        last_occurrence_date: 1.month.ago.to_date, next_expected_date: Date.current
      )
    end
end
