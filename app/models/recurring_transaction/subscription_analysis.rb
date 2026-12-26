# The subscriptions segment's deterministic analysis: the "finanzguru"
# readout built from rows the page already has. It names what the family's
# subscriptions cost per month and per year, which ones raised their price
# inside the advisory window, which active ones nobody has paid inside the
# stale window (cancel candidates, each with the monthly equivalent that
# canceling would save) and where the biggest share of the money goes.
#
# No AI, no extra queries: the series arrive with their recurrence rules and
# price changes preloaded, and the stale ids come from the advisory the view
# built for its strip, so the analysis reuses the pass it already paid for.
# A series whose currency cannot exchange into the family currency stays
# countable -- its money is left out of the sums and counted as unconvertible,
# the same trade-off the segment's rollup already makes.
class RecurringTransaction::SubscriptionAnalysis
  # The same window the strip counts a price change in, so a rise this
  # section lists is the same one the strip's chip links to the filter with.
  PRICE_CHANGE_WINDOW = RecurringTransaction::SubscriptionAdvisory::PRICE_CHANGE_WINDOW

  # Five keeps the cost table a summary, not a second list.
  TOP_LIMIT = 5

  # One series' cost picture: the monthly equivalent and the annualized cost
  # in the family currency, or nil amounts when no rate exists for either.
  CostRow = Data.define(:series, :monthly, :annual) do
    def convertible?
      monthly.present?
    end
  end

  # One price rise: the delta as it landed, in the family currency when a
  # rate exists; native_delta keeps the series' own words otherwise.
  PriceRiseRow = Data.define(:series, :change, :delta, :native_delta, :percent)

  # One cost figure: one series' rate picture.
  def initialize(family, subscriptions, stale_series_ids: Set.new)
    @family = family
    @subscriptions = subscriptions
    @stale_series_ids = stale_series_ids
  end

  # How many subscriptions the analysis is speaking for: the active ones.
  def count
    cost_rows.size
  end

  # The active subscriptions' monthly cost, or nil when none convert.
  def monthly
    total_monthly(convertible_cost_rows)
  end

  # The same commitment read as a year.
  def annual
    monthly && monthly * 12
  end

  # The active series that could not be priced in the family currency.
  def unconvertible
    cost_rows.count { |row| !row.convertible? }
  end

  # The single most expensive subscription, by annualized cost.
  def biggest
    top.first
  end

  # Series with a price rise inside the window, newest first. One row per
  # series: a series that rose twice this year is still one thing to cancel.
  def price_rises
    @price_rises ||= @subscriptions
      .reject(&:ended?)
      .filter_map { |series| latest_rise_in(series) }
      .sort_by { |row| [ row.change.effective_on, row.series.name ] }
      .reverse
  end

  # Active series nobody paid inside the stale window, biggest potential
  # saving first. A series with no rate into the family currency still
  # keeps its place in the list, priced in its own words.
  def stale
    @stale ||= cost_rows
      .select { |row| @stale_series_ids.include?(row.series.id) }
      .sort_by { |row| row.convertible? ? -row.monthly.amount : Float::INFINITY }
  end

  # What canceling every stale series would save, or nil when nothing in the
  # list converts that way.
  def stale_savings
    total_monthly(stale.select(&:convertible?))
  end

  # The subscriptions worth a table, biggest annualized first.
  def top
    @top ||= convertible_cost_rows
      .sort_by { |row| -row.annual.amount }
      .first(TOP_LIMIT)
  end

  # Anything to say at all? A family whose subscriptions are all paused (or
  # undetected) gets the section's space back.
  def anything?
    count.positive? || price_rises.any? || stale.any?
  end

  private
    # Only an active series is money leaving the house on schedule, so only
    # active ones carry weight in cost, staleness and ranking -- the same
    # population the segment's rollup totals.
    def cost_rows
      @cost_rows ||= @subscriptions.filter_map do |series|
        next unless series.active?

        monthly = series.monthly_equivalent_amount.abs
        # An unconvertible series is excluded, never a crash -- the same
        # trade-off the rollup makes, and the unconvertible count feeds the
        # section's warning line.
        monthly =
          begin
            monthly.exchange_to(target)
          rescue Money::ConversionError
            nil
          end
        CostRow.new(series:, monthly:, annual: monthly && monthly * 12)
      end
    end

    def convertible_cost_rows
      cost_rows.select(&:convertible?)
    end

    # The most recent rise inside the window for one series, or nil when the
    # series never went up in that time.
    def latest_rise_in(series)
      change = series.recurring_price_changes
                    .select { |rise| recent_rise?(rise) }
                    .max_by(&:effective_on)
      return unless change

      # The delta as it landed, localized into the family currency when a
      # rate exists; native keeps the series' own words otherwise.
      native_delta = Money.new(change.new_amount - change.previous_amount, change.currency)
      delta =
        begin
          native_delta.exchange_to(target)
        rescue Money::ConversionError
          nil
        end

      PriceRiseRow.new(
        series:,
        change:,
        delta:,
        native_delta:,
        percent: (change.shift * 100).round
      )
    end

    # A rise is a rise: drops are history, and this is the same window the
    # strip's price-hike chip uses.
    def recent_rise?(change)
      change.effective_on >= PRICE_CHANGE_WINDOW.ago.to_date &&
        change.new_amount > change.previous_amount
    end

    def total_monthly(rows)
      rows.reduce(Money.new(0, target)) { |sum, row| sum + row.monthly } if rows.any?
    end

    def target
      @target ||= @family.currency
    end
end
