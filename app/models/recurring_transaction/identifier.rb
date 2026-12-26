class RecurringTransaction
  # Bills subsystem: detection now clusters amounts within a tolerance rather
  # than requiring an exact match, claims existing series instead of duplicating
  # them, lands unclaimed patterns as `suggested`, and offers candidate patterns
  # to the add-bill pickers.
  class Identifier
    # Ids of the series the last identify_recurring_patterns run attributed
    # ordinary charges to, by claiming or creating them.
    attr_reader :family, :claimed_series_ids

    def initialize(family)
      @family = family
      @claimed_series_ids = []
    end

    # Amounts within this percentage of a cluster's running mean belong to the
    # same obligation, so a price creep stays one series instead of forking a
    # new row per price. Mirrors the recurring_transactions.amount_tolerance_pct
    # column default.
    DEFAULT_TOLERANCE_PCT = 7.5

    # Sub-dollar patterns (penny vault transfers, rounding sweeps) are never
    # worth offering as a bill or income starting point.
    MINIMUM_CANDIDATE_AMOUNT = 1

    # How far back the detector reads. Three months had shown every monthly
    # bill a family carries, but a quarterly series counts once inside it and
    # an annual one not at all: neither could ever be detected. A year and a
    # month holds four quarterly observations and two annual ones, and lets a
    # dropped month inside a monthly cadence still read as recurring.
    DETECTION_LOOKBACK_MONTHS = 13

    # Inter-occurrence day gaps, mapped to cadences: the core band spans
    # the posting drift around a nominal period, the skip bound is how far
    # a gap may stretch between observed occurrences -- a wholly missed
    # month still reads as monthly, but a series dead for a whole cycle does
    # not -- and a claim needs at least one gap inside the core band to count
    # as the cadence at all. The periods are far enough apart that a
    # quarterly run can never read as monthly, and a gap outside every band
    # means "not recurring enough to schedule".
    CADENCE_BANDS = {
      weekly:    [ 6..8,     15 ],
      biweekly:  [ 13..15,   29 ],
      monthly:   [ 27..34,   62 ],
      quarterly: [ 80..100, 184 ],
      annual:    [ 350..382, nil ]
    }.freeze

    # A 13-month lookback can never hold three annual charges, so the annual
    # cadence is the one exception to the occurrence floor detection asks.
    ANNUAL_MIN_OCCURRENCES = 2

    # How recent the last observed charge may be, by cadence, for a pattern
    # to count as live: a bill that already missed two of its own cycles is
    # one the user cancelled, not one detection should re-propose. The
    # monthly bound is the historical gate.
    LIVE_WITHIN_DAYS = { weekly: 14, biweekly: 21, monthly: 45, quarterly: 100, annual: 370 }.freeze

    # The far side of an internal movement rarely posts the same day as its
    # source leg (a card payment drafts the checking account today and lands
    # on the card a day or two later; a savings sweep can trail by a week of
    # settlement). Legs pairing within this window count as one transfer.
    MIRROR_DATE_TOLERANCE_DAYS = 7

    # Month-anchored subscriptions land inside a detection-only window wider
    # than the payment path's: a charge due on a weekend posts on the next
    # business day and a statement batch can shift postings by a week, so the
    # observed day-of-month of a real subscription wanders well past the +-2
    # the matcher pays borders in. A diagnosed live series -- 11 occurrences,
    # 33-day median gaps, day-of-month spread 5, one missed month -- was
    # rejected wholesale under the strict gate, which is why the whole shape
    # is tolerated here. Scope matters as much as the number: this window is
    # detection-only and never widens Schedule::DAY_MATCH_TOLERANCE, which the
    # matcher, occurrence windows and price absorption all use at payment
    # time. Weekly and biweekly cadences keep the strict window: a week-
    # anchored series is classified by weekday before day-of-month ever
    # votes, and their day guard carries nothing posting drift.
    DETECTION_DAY_TOLERANCE = 6

    # Usage-billed subscriptions (phone contracts, metered plans) keep their
    # day airtight but their amount swings with consumption -- 7.5% bands split
    # them into amount clusters too small for any cadence to see. When the
    # strict-clustering of a group produced no series at all, a wider
    # amount band may re-cluster it, accepted only because the shape is the
    # exact opposite of noise: many occurrences, day-of-month inside the
    # payment path's own strict +-2 window, gaps that vote monthly. Suggestions
    # still wait for the user either way, so nothing is ever auto-active
    # from the looser band; a genuinely-variable price tier inside it folds
    # into a variance band instead of two dead clusters.
    USAGE_BILLED_TOLERANCE_PCT = 25
    USAGE_BILLED_MIN_OCCURRENCES = 4

    # Accounts whose activity is never a bill or an income source. Brokerage and
    # retirement feeds deliver dividends, reinvestments and payroll
    # contributions as plain Transaction rows rather than Trades, on a fixed
    # monthly cadence and in tightly clustered amounts -- the exact shape the
    # detector looks for. Left in, a fund's monthly dividend is offered as a
    # subscription, and a 401k contribution is detected as recurring INCOME
    # because it is an inflow to the account, which inflates cash-flow
    # projections. Trades are already skipped via the entryable_type filter;
    # this covers the same activity when a provider reports it as a transaction.
    #
    # accountable_type is nullable, and SQL NOT IN never matches NULL, so the
    # predicates below admit NULL explicitly rather than silently dropping
    # entries from an account whose type was never set.
    NON_BILLABLE_ACCOUNTABLE_TYPES = %w[Investment Crypto].freeze

    # The deterministic clustering key for raw bank labels: one subscription's
    # occurrences arrive with per-row noise ("SPOTIFY NV TECHNOL BR0372 14,99 EUR
    # CNF 4711/TERMINA A", "PAYPAL *APPLE 1234", "CEDIS 88") that has nothing
    # to do with WHICH payee was paid, and grouping by the raw label never
    # compares two of them as equal -- the exact gap that a family without the
    # LLM-based merchant normalization still sees (the LLM route needs a
    # provider and an active rule, so detection must never depend on it).
    #
    # The heavyweight strip (rails, posting dates, masked PANs, reference
    # numbers, aggregator prefixes) already exists and runs first:
    # Transaction::LabelNormalizer. What is left is the residue a display name
    # may keep but a KEY must drop, as a focused, commented matcher list --
    # no giant regex wall by design.
    CLUSTER_LABEL_NOISE = [
      # Amounts and their currency, either order, any bank separator style:
      # "14,99 EUR", "EUR 3.40", "$9.99".
      /\b\d+(?:[.,]\d{1,2})?\s*(?:eur|usd|chf|gbp|cad|sek|dkk|nok|pln|czk|huf)\b/i,
      /\b(?:eur|usd|chf|gbp|cad|sek|dkk|nok|pln|czk|huf)\s+\d+(?:[.,]\d{1,2})?\b/i,
      # A bare two-decimal amount standing on its own token: "14,99", "9.99",
      # with or without a currency symbol next to it.
      /[$£€]\s*\d+(?:[.,]\d{1,2})?|\b\d{1,6}[.,]\d{2}\b/,
      # Card masks and a trailing bare last-four: "Netfix**** 1234",
      # "PAYPAL *APPLE x1234", "APPLE 73" -- grouping keeps one key per card
      # number even when the bank rotates the masked digits per row.
      /[*x×]{2,}\s*\d{0,4}\b/i,
      /\b\d{4}\s*[*x×]{2,}/i,
      /\bx\d{2,6}\b/i,
      # A trailing bare number run -- masked PAN last-fours and statement
      # reference numbers -- goes, if the merchant words made the same key.
      /(?:\s\d{4,})\z/,
      # Booking / confirmation tokens and the numbers they guard, including the
      # mid-word bank truncations of "TERMINAL": "CNF 4711", "TERMINA A",
      # "REFERENCE 88", "TERMINAT N0123456". The number tail is optional but,
      # when present, takes its separator with it ("REF #0013332881").
      # "APPL" is a merchant POINT-OF-SALE code, only ever accompanied by
      # digits, so it is stripped in that form alone and never as a standing
      # word.
      /\b(?:cnf|ref(?:erenc\w*)?|mandat(?:e|s\s*referenz)?|termina\w*)\.?(?:\s*[:#\-]?\s*\d+)?/i,
      /\bappl\.?\s*\d{3,6}\b/i
    ].freeze

    # Read-only: recurring-shaped patterns NOT already covered by an
    # existing series, for the add-dialog picker. Two consistent
    # occurrences are enough to OFFER a candidate (the automatic pipeline
    # keeps requiring three to act on its own).
    def candidate_patterns(sign: :outflow, min_occurrences: 2)
      wanted_negative = sign == :inflow
      existing_by_identity = family.recurring_transactions.to_a.group_by { |recurring| identity_key(recurring) }

      collect_patterns(min_occurrences: min_occurrences).select do |pattern|
        next false unless pattern[:amount].negative? == wanted_negative
        next false if pattern[:expected_amount_avg].abs < MINIMUM_CANDIDATE_AMOUNT

        candidates = existing_by_identity[pattern_identity(pattern)] || []
        nearest_within_tolerance(candidates, pattern[:expected_amount_avg]).nil?
      end
    end

    # Income candidates are source-based, not amount-clustered: a variable
    # paycheck (weekly hours) never forms an amount cluster and rarely
    # lands on the same day of the month, but several deposits from one
    # source inside the lookback is exactly what a payday source looks
    # like. Bills keep the stricter pattern shape via candidate_patterns.
    def income_source_candidates(lookback: 90.days, min_occurrences: 2)
      declared_income = family.recurring_transactions.where(bill_type: "income").to_a

      inflows = family.entries
        .joins("INNER JOIN transactions ON transactions.id = entries.entryable_id")
        .where(entryable_type: "Transaction")
        .where("accounts.accountable_type IS NULL OR accounts.accountable_type NOT IN (?)", NON_BILLABLE_ACCOUNTABLE_TYPES)
        .where("entries.date >= ?", lookback.ago.to_date)
        .where("entries.amount < 0")
        .where.not("transactions.kind": Transaction::TRANSFER_KINDS)
        .includes(entryable: :merchant)
        .to_a

      inflows
        .group_by do |entry|
          [ entry_identifier(entry.entryable, entry), entry.currency, entry.account_id ]
        end
        .filter_map do |(identifier, currency, account_id), group|
          next if group.size < min_occurrences

          amounts = group.map { |entry| entry.amount.abs }
          next if (amounts.sum / amounts.size) < MINIMUM_CANDIDATE_AMOUNT
          next if claimed_income_source?(declared_income, identifier, currency, account_id)

          last_occurrence = group.max_by(&:date)

          {
            name: identifier.first == :name ? effective_entry_name(last_occurrence) : nil,
            merchant_id: identifier.first == :merchant ? identifier.last : nil,
            currency: currency,
            account_id: account_id,
            amount: last_occurrence.amount,
            expected_amount_avg: -(amounts.sum / amounts.size),
            last_occurrence_date: last_occurrence.date,
            occurrence_count: group.size,
            entries: group
          }
        end
        .sort_by { |candidate| -candidate[:entries].sum { |entry| entry.amount.abs } }
    end

    # Identify and create/update recurring transactions for the family
    def identify_recurring_patterns
      claimed_series_ids.clear
      three_months_ago = 3.months.ago.to_date
      recurring_patterns = collect_patterns(min_occurrences: 3)

      # Internal movement between the family's own accounts arrives as one
      # outflow pattern in the source account and a mirrored inflow pattern in
      # the destination -- card payments, savings sweeps, loan drafts that the
      # provider never linked into a Transfer pair. Left alone, each side is
      # proposed separately, so every internal sweep shows up twice: as a bill
      # AND as income. A mirrored pair instead becomes one suggested transfer
      # series on the source account with the destination set to the mirror's,
      # the shape the rest of the subsystem already understands.
      mirrors_by_outflow = transfer_mirrors_by_outflow(recurring_patterns)
      mirrored_inflows = mirrors_by_outflow.values

      # Claim-or-create. Existing rows are grouped by identity (merchant or
      # name, currency, account) and each pattern claims the nearest existing
      # series whose amount sits within tolerance -- INCLUDING manual and
      # ended rows, so detection can never recreate a bill the user already
      # declared by hand or dismissed. Only an unclaimed pattern creates a
      # row, and it lands as `suggested`, awaiting confirmation.
      existing_by_identity = family.recurring_transactions.to_a.group_by { |recurring| identity_key(recurring) }

      preload_series_to_refresh(recurring_patterns, existing_by_identity)

      recurring_patterns.each do |pattern|
        # A mirrored pair is one internal movement, recorded once: the outflow
        # leg claims or creates a transfer series, so the inflow leg is never
        # offered as a bill or an income source on its own.
        if (mirror = mirrors_by_outflow[pattern])
          claim_or_create_transfer_series(pattern, mirror)
          next
        end
        next if mirrored_inflows.include?(pattern)

        identity = pattern_identity(pattern)
        candidates = existing_by_identity[identity] || []
        candidates += legacy_aggregator_candidates(existing_by_identity, pattern)
        claimed = nearest_within_tolerance(candidates.uniq, pattern[:expected_amount_avg])

        if claimed
          # Manual rows are refreshed by the dedicated variance pass; ended
          # rows are tombstones (the user dismissed or cancelled the bill).
          # A reference-only series is tracked by its note alone, not by the
          # name or merchant groups this pass refreshes it from.
          next if claimed.manual? || claimed.ended? || claimed.reference_only?

          update_claimed_series(claimed, pattern)
          next
        end

        # A cluster beyond every claim's tolerance but landing on the only
        # claimable series' day, right after that series' own stop, at the
        # same cadence, is the same obligation at a new price: the rise is
        # absorbed rather than proposed as a sibling series. A second tier
        # someone genuinely pays survives, its dates interleaving this
        # cluster's instead of following it.
        next if absorb_price_change(candidates, pattern)

        begin
          created = create_suggested_series(pattern, scoped: candidates.any?)
          claimed_series_ids << created.id
          (existing_by_identity[identity] ||= []) << created
        rescue ActiveRecord::RecordNotUnique
          # Race: another process created the same identity between load and
          # save. Re-read and treat it as the claimed series.
          racer = family.recurring_transactions.find_by(identity_conditions(pattern, scoped: candidates.any?))
          next unless racer
          next if racer.manual? || racer.ended? || racer.reference_only?

          update_claimed_series(racer, pattern)
        end
      end

      # Also check for manual recurring transactions that might need variance updates
      update_manual_recurring_transactions(three_months_ago)

      recurring_patterns.size
    end

    # Update variance for existing manual recurring transactions.
    #
    # Transfer rows (destination_account_id present) are skipped: their
    # variance / occurrence tracking would need pair-detection across
    # both endpoints rather than the single-account name/merchant match
    # the helper performs. Issue #1590 tracks the proper Cleaner-aware
    # matching for recurring transfers.
    def update_manual_recurring_transactions(_since_date)
      manual_recurring_transactions = family.recurring_transactions
        .where(manual: true, status: "active", destination_account_id: nil)
        .includes(:account)
        .to_a

      matching_entries_by_recurring_id = matching_entries_by_manual_recurring_id(
        manual_recurring_transactions,
        lookback_months: 6
      )

      manual_recurring_transactions.each do |recurring|
        matching_entries = matching_entries_by_recurring_id.fetch(recurring.id, [])
        next if matching_entries.empty?

        # Extract amounts and dates from all matching entries
        matching_amounts = matching_entries.map(&:amount)
        last_entry = matching_entries.max_by(&:date)

        # Recalculate variance from all occurrences (including identical amounts)
        # The series' own schedule computes the next date so a manual row
        # with weekly or other non-monthly rules advances on its real
        # cadence; legacy monthly rows keep byte-identical behavior.
        recurring.update!(
          expected_amount_min: matching_amounts.min,
          expected_amount_max: matching_amounts.max,
          expected_amount_avg: matching_amounts.sum / matching_amounts.size,
          occurrence_count: matching_amounts.size,
          last_occurrence_date: last_entry.date,
          next_expected_date: recurring.schedule.next_occurrence_after(last_entry.date)
        )

        fill_blank_category(recurring, modal_category_id(matching_entries))
      end
    end

    private
      # Identity as the unique indexes see it, minus dedup_scope: several
      # series can legitimately share this key (subscription tiers), which is
      # exactly why claiming goes through amount-nearness rather than lookup.
      # Name-based identities read through cluster_label so detected series and
      # the raw labels that found them meet in the same key space.
      def identity_key(recurring)
        identifier = recurring.merchant_id.present? ? [ :merchant, recurring.merchant_id ] : [ :name, cluster_label(recurring.matcher_name) ]
        [ identifier, recurring.currency, recurring.account_id, recurring.destination_account_id ]
      end

      # Shared pattern collection: groups the detection window's non-transfer
      # entries by identity, clusters amounts within tolerance, and keeps
      # clusters that recur on a recognizable cadence. The caller decides how
      # many occurrences constitute a pattern.
      def collect_patterns(min_occurrences:)
        lookback_date = DETECTION_LOOKBACK_MONTHS.months.ago.to_date

        # Skip transfer-kind transactions: they're one half of a Transfer pair, so grouping them
        # under their single account would produce incoherent recurring "patterns" that don't
        # represent the underlying account-pair flow. Recurring transfers are tracked on a
        # different shape (RecurringTransaction with destination_account_id). Filtering at the
        # SQL level avoids loading and discarding transfer entries for a busy family.
        entries_with_transactions = family.entries
          .joins("INNER JOIN transactions ON transactions.id = entries.entryable_id")
          .where(entryable_type: "Transaction")
          .where("accounts.accountable_type IS NULL OR accounts.accountable_type NOT IN (?)", NON_BILLABLE_ACCOUNTABLE_TYPES)
          .where("entries.date >= ?", lookback_date)
          .where.not("transactions.kind": Transaction::TRANSFER_KINDS)
          .includes(entryable: :merchant)
          .to_a

        # Group by merchant (if present) or the label's clustering key, plus
        # currency and account -- deliberately NOT by amount. Amounts are
        # clustered within tolerance inside each group, so three subscription
        # tiers to one merchant remain three patterns while a price creep
        # stays one. Raw labels carry per-occurrence noise (posting batches,
        # card masks, reference tokens) that never labels the same payee twice
        # the same way, so name grouping goes through the deterministic,
        # LLM-free cluster_label below -- see its own comment for what that
        # strips. Aggregator-routed movements (PayPal and kin) read their
        # identity out of the structured remittance through entry_identifier,
        # so the rail one family's subscriptions share never becomes the group.
        grouped_transactions = entries_with_transactions
          .select { |entry| entry.entryable.is_a?(Transaction) }
          .group_by do |entry|
            [ entry_identifier(entry.entryable, entry), entry.currency, entry.account_id ]
          end

        patterns = []

        grouped_transactions.each do |(identifier, currency, account_id), entries|
          found = cluster_by_amount(entries).filter_map do |cluster|
            pattern_from_cluster(cluster, identifier, currency, account_id, min_occurrences)
          end
          patterns.concat(found)

          next unless found.empty?
          # The group's own newest charge is the liveness evidence for a
          # usage-billed shape: the newest amount can sit past the fallback
          # band's reach, which would otherwise age the surviving cluster.
          usage_liveness_floor = entries.max_by(&:date).date
          usage_billed_clusters(entries).each do |cluster|
            pattern = pattern_from_cluster(cluster, identifier, currency, account_id, min_occurrences,
                                           fallback: USAGE_BILLED_MIN_OCCURRENCES,
                                           liveness_floor: usage_liveness_floor)
            patterns << pattern if pattern
          end
        end

        patterns
      end

      # Splits a group's entries into amount clusters: sorted by amount, an
      # entry joins the current cluster while it sits within tolerance of the
      # cluster's running mean, else starts a new one. Comparing against the
      # mean (not the neighbor) stops a chain of small steps from drifting one
      # cluster across genuinely different prices.
      def cluster_by_amount(entries, tolerance_pct: DEFAULT_TOLERANCE_PCT)
        clusters = []

        entries.sort_by(&:amount).each do |entry|
          current = clusters.last

          if current && within_tolerance?(cluster_mean(current), entry.amount, tolerance_pct)
            current << entry
          else
            clusters << [ entry ]
          end
        end

        clusters
      end

      def cluster_mean(cluster)
        cluster.sum(&:amount) / cluster.size
      end

      def within_tolerance?(reference, amount, tolerance_pct = DEFAULT_TOLERANCE_PCT)
        (amount - reference).abs <= reference.abs * (tolerance_pct / 100.0)
      end

      # Builds a pattern from one amount cluster, or nil when the cluster
      # carries no schedule worth proposing. The fallback floor overrides the
      # caller's occurrence minimum for usage-billed shapes, whose wider
      # amount band deserves its own evidence bar. liveness_floor carries the
      # newest charge of the whole label/merchant group the cluster was cut
      # from, used only by the usage-billed fallback: usage can push the
      # newest charge past the fallback band's reach, splitting it off from
      # the surviving cluster, and the resulting older-than-45-day "last
      # occurrence" would misread a series the family still paid this month as
      # dead. Liveness tracks reality, not clustering: a group that charged
      # this month is alive. The strict path passes no floor, so normal
      # clusters keep the historical gate on their own newest occurrence.
      def pattern_from_cluster(cluster, identifier, currency, account_id, min_occurrences, fallback: nil, liveness_floor: nil)
        cadence = classify_cadence(cluster)
        return nil if cadence.nil?

        minimum = cadence == :annual ? ANNUAL_MIN_OCCURRENCES : [ min_occurrences, fallback ].compact.max
        return nil if cluster.size < minimum

        # A cadence's own liveness: the last charge must have been recent
        # enough that the series is still alive, not one the user
        # cancelled a cycle or two ago.
        last_occurrence = cluster.max_by(&:date)
        liveness_date = [ last_occurrence.date, liveness_floor ].compact.max
        return nil if liveness_date < LIVE_WITHIN_DAYS.fetch(cadence).days.ago.to_date

        first_occurrence = cluster.min_by(&:date)
        days_of_month = cluster.map { |e| e.date.day }.sort
        amounts = cluster.map(&:amount)
        identifier_type, identifier_value = identifier

        pattern = {
          # The most recent charge is the current price; the cluster's
          # spread is recorded as the variance band.
          amount: last_occurrence.amount,
          expected_amount_min: amounts.min,
          expected_amount_max: amounts.max,
          expected_amount_avg: amounts.sum / amounts.size,
          currency: currency,
          account_id: account_id,
          expected_day_of_month: calculate_expected_day(days_of_month),
          last_occurrence_date: last_occurrence.date,
          first_occurrence_date: first_occurrence.date,
          occurrence_count: cluster.size,
          cadence: cadence,
          month_of_year: last_occurrence.date.month,
          entries: cluster
        }

        # A weekly or biweekly cadence lives on its weekday; the day of
        # month column only carries it for display.
        pattern[:weekday] = last_occurrence.date.wday if %i[weekly biweekly].include?(cadence)

        if identifier_type == :merchant
          pattern[:merchant_id] = identifier_value
        else
          # The label the group's occurrences all share after clustering, kept
          # off the group key so suggestions present the payee the user
          # recognizes, not its lowercase clustering key. Per-cluster, not
          # per-group: a group whose two clusters carry different label noise
          # each present their own current label. Aggregator-routed clusters
          # present the remittance payee for the same reason, with the raw
          # label kept alongside for the legacy claim in identify_recurring_
          # patterns.
          pattern[:name] = effective_entry_name(last_occurrence)
          pattern[:raw_name] = last_occurrence.name
        end

        pattern
      end

      # The usage-billed amount clusters for a group whose strict clustering
      # produced nothing: see USAGE_BILLED_TOLERANCE_PCT for the why, and the
      # gates below for the only shapes admitted. Each surviving cluster must
      # itself be a tight-day monthly of at least the fallback floor --
      # occurrence count, day spread and cadence are all judged per cluster,
      # never on the group as a whole, so a group that is a usage-billed bill
      # plus a burst of one-offs does not get its one-offs folded in.
      def usage_billed_clusters(entries)
        return [] unless entries.size >= USAGE_BILLED_MIN_OCCURRENCES

        cluster_by_amount(entries, tolerance_pct: USAGE_BILLED_TOLERANCE_PCT).select do |cluster|
          next false unless cluster.size >= USAGE_BILLED_MIN_OCCURRENCES

          dates = cluster.map(&:date).sort
          gaps = dates.each_cons(2).map { |a, b| (b - a).to_i }
          monthly_core, _skip_bound = CADENCE_BANDS[:monthly]
          next false unless monthly_core.cover?(median(gaps))

          # Day-of-month spread inside the payment path's own strict window:
          # usage billing moves the amount, never the day.
          next false unless days_cluster_together?(dates.map(&:day))

          true
        end
      end

      def median(values)
        sorted = values.sort
        sorted[sorted.size / 2]
      end

      # A payday source is claimed by ANY declared income series sharing its
      # identity, regardless of amount: variable pay means amount-nearness is
      # meaningless for income.
      def claimed_income_source?(declared_income, identifier, currency, account_id)
        identifier_type, identifier_value = identifier

        declared_income.any? do |recurring|
          next false unless recurring.currency == currency
          next false if recurring.account_id.present? && recurring.account_id != account_id

          if identifier_type == :merchant
            recurring.merchant_id == identifier_value
          else
            recurring.merchant_id.nil? && cluster_label(recurring.matcher_name) == identifier_value
          end
        end
      end

      def nearest_within_tolerance(candidates, target_amount)
        candidates
          .select { |recurring| within_tolerance?(target_amount, recurring.amount) }
          .min_by { |recurring| (recurring.amount - target_amount).abs }
      end

      # update_claimed_series reads each series' recurrence_rules
      # (sync_monthly_rule_day, Schedule.for) and accounts
      # (accounts_belong_to_family on update!). Batch-load them for only the
      # series this run will refresh -- not the manual/ended tombstones or
      # unmatched rows that stay in existing_by_identity purely for claiming.
      # Read-only and best-effort: a series missed here just loads lazily.
      def preload_series_to_refresh(recurring_patterns, existing_by_identity)
        to_refresh = recurring_patterns.filter_map do |pattern|
          claimed = nearest_within_tolerance(existing_by_identity[pattern_identity(pattern)] || [], pattern[:expected_amount_avg])
          claimed unless claimed.nil? || claimed.manual? || claimed.ended? || claimed.reference_only?
        end.uniq

        return if to_refresh.empty?

        ActiveRecord::Associations::Preloader.new(
          records: to_refresh,
          associations: [ :recurrence_rules, :account, :destination_account ]
        ).call
      end

      # A pattern whose payee came out of the remittance can claim a series
      # detection named by the rail before the extraction existed: that
      # series' identity is the rail's label, so for the same account it is a
      # legitimate claim key for the same obligation -- the stale suggestion
      # heals under its recognizable name instead of sitting beside a fresh
      # duplicate.
      def legacy_aggregator_candidates(existing_by_identity, pattern)
        return [] if pattern[:raw_name].blank? || pattern[:name].blank?
        return [] if cluster_label(pattern[:raw_name]) == cluster_label(pattern[:name])

        key = [ [ :name, cluster_label(pattern[:raw_name]) ], pattern[:currency], pattern[:account_id], nil ]
        existing_by_identity[key] || []
      end

      # Same shape as identity_key, built from a detected pattern.
      def pattern_identity(pattern)
        [ pattern[:merchant_id] ? [ :merchant, pattern[:merchant_id] ] : [ :name, cluster_label(pattern[:name]) ],
          pattern[:currency], pattern[:account_id], nil ]
      end

      # Outflow pattern -> its mirrored inflow pattern, for the internal
      # movements MIRROR_DATE_TOLERANCE_DAYS describes. Patterns share a flow
      # key when they name the same payee in the same currency -- label
      # compared through cluster_label, exactly the way the claim-or-create
      # pass groups series -- and a pair mirrors when the legs live on
      # different accounts, near-equal amounts vote the same obligation, and
      # every inflow occurrence posts within tolerance of an outflow one.
      def transfer_mirrors_by_outflow(patterns)
        inflows_by_flow_key = Hash.new { |hash, key| hash[key] = [] }
        patterns.each do |pattern|
          next unless pattern[:amount].negative?
          inflows_by_flow_key[flow_key(pattern)] << pattern
        end

        mirrors = {}
        patterns.each do |outflow|
          next unless outflow[:amount].positive?
          mirror = inflows_by_flow_key[flow_key(outflow)]
            .find { |inflow| mirrored_flow?(outflow, inflow) }
          mirrors[outflow] = mirror if mirror
        end
        mirrors
      end

      def flow_key(pattern)
        identifier = pattern[:merchant_id].present? ? [ :merchant, pattern[:merchant_id] ] : [ :name, cluster_label(pattern[:name]) ]
        [ identifier, pattern[:currency] ]
      end

      def mirrored_flow?(outflow, inflow)
        return false if outflow[:account_id] == inflow[:account_id]
        return false unless within_tolerance?(outflow[:expected_amount_avg], inflow[:expected_amount_avg].abs)

        outflow_dates = outflow[:entries].map(&:date)
        inflow[:entries].all? do |entry|
          outflow_dates.any? { |date| (entry.date - date).abs <= MIRROR_DATE_TOLERANCE_DAYS }
        end
      end

      # The mirror's outflow leg either claims an existing series on the
      # account pair -- including the manual one the user marked themselves
      # and the ended one they dismissed, either of which must not be
      # recreated -- or lands as one suggested transfer series. The surround-
      # ing sub-systems (matcher, allocator, paycheck planner) already read
      # the destination_account_id shape, so nothing else changes for them.
      def claim_or_create_transfer_series(outflow, mirror)
        existing = family.recurring_transactions
          .where(account_id: outflow[:account_id], destination_account_id: mirror[:account_id])
          .select { |recurring| transfer_identity_matches?(recurring, outflow) }

        claimed = existing.min_by { |recurring| (recurring.amount - outflow[:expected_amount_avg]).abs }
        if claimed
          claimed_series_ids << claimed.id
          return
        end

        series = family.recurring_transactions.new(
          account_id: outflow[:account_id],
          destination_account_id: mirror[:account_id],
          merchant_id: outflow[:merchant_id],
          name: outflow[:merchant_id].present? ? nil : outflow[:name],
          currency: outflow[:currency],
          dedup_scope: outflow[:expected_amount_avg].round(2).to_s("F"),
          amount: outflow[:amount],
          expected_amount_min: outflow[:expected_amount_min],
          expected_amount_max: outflow[:expected_amount_max],
          expected_amount_avg: outflow[:expected_amount_avg],
          expected_day_of_month: outflow[:expected_day_of_month],
          last_occurrence_date: outflow[:last_occurrence_date],
          next_expected_date: calculate_next_expected_date(outflow[:last_occurrence_date], outflow[:expected_day_of_month]),
          occurrence_count: outflow[:occurrence_count],
          status: "suggested",
          bill_type: "transfer",
          manual: false,
          matcher_hints: outflow[:name] ? { "detected_name" => outflow[:name] } : {}
        )

        apply_detected_schedule(series, outflow)
        series.save!
        claimed_series_ids << series.id
        series
      end

      # A series claims the outflow leg of a mirrored pair when it identifies
      # the same payee (merchant or cluster label) and runs between the same
      # accounts. Amount is deliberately NOT part of this match: variable
      # sweep amounts are the same standing movement at a different volume,
      # and the unique index keeps tiers apart through dedup_scope.
      def transfer_identity_matches?(recurring, outflow)
        if outflow[:merchant_id].present?
          recurring.merchant_id == outflow[:merchant_id]
        else
          recurring.merchant_id.nil? && cluster_label(recurring.matcher_name) == cluster_label(outflow[:name])
        end
      end

      # A banked movement's identifying name: its own name, unless that name
      # is the aggregator rail a PayPal-routed charge carries -- then the
      # structured remittance payee is the name that identifies the payment.
      # Rows that predate the import-side extraction (or that a sync lock
      # kept under the rail's name) still group and present as the payee they
      # actually paid, instead of collapsing every PayPal subscription into
      # one "PayPal" group.
      def effective_entry_name(entry)
        Entry::RemittancePayee.effective_name(
          counterparty: entry.name,
          remittance_lines: Entry::RemittancePayee.entry_lines(entry)
        )
      end

      # The identity a movement groups under: its merchant, unless that
      # merchant is itself the aggregator rail (a pre-extraction "PayPal"
      # merchant row sorts every routed purchase into one bucket no detection
      # can recover from) -- then the effective name decides.
      def entry_identifier(transaction, entry)
        merchant_name = transaction.merchant&.name
        if transaction.merchant_id.present? && !Entry::RemittancePayee.aggregator_counterparty?(merchant_name)
          [ :merchant, transaction.merchant_id ]
        else
          [ :name, cluster_label(effective_entry_name(entry), on: entry.date) ]
        end
      end

      # The key two raw labels must share for detection to group them as one
      # payee: LabelNormalizer's deterministic noise strip first, then the
      # focused CLUSTER_LABEL_NOISE matchers for label residue a display name
      # may keep but a grouping key must not. Purely a grouping space -- the
      # series' display name stays the raw label its occurrences carry, and
      # the stored matcher (`matcher_name`) keeps it either way, so nothing is
      # re-written from this method, it is only read through.
      def cluster_label(name, on: nil)
        cleaned = Transaction::LabelNormalizer.normalize(name || "", on: on, region: family.country).name.downcase

        CLUSTER_LABEL_NOISE.each { |pattern| cleaned = cleaned.gsub(pattern, " ") }

        cleaned
          .gsub(/['"«»„]|\p{Quotation Mark}/u, " ")
          .gsub(/\s+/, " ")
          .strip
          # Trailing single-letter orphans are residue of the stripped booking
          # tokens ("TERMINA A"): drop the last one once the tokens are gone.
          .sub(/\s\p{L}\z/, "")
      end

      # Refreshes a claimed series' cadence bookkeeping and variance band.
      # Amount and status are left alone (price changes belong to
      # PriceChangeDetector), and so is the due day once the user has pinned
      # the schedule.
      def update_claimed_series(recurring, pattern)
        claimed_series_ids << recurring.id
        # A detected day shift lands before the date math, so the persisted
        # next_expected_date agrees with the regenerated occurrences instead
        # of keeping the old day for a cycle.
        recurring.last_occurrence_date = pattern[:last_occurrence_date]
        unless recurring.schedule_pinned?
          recurring.expected_day_of_month = pattern[:expected_day_of_month]
          sync_monthly_rule_day(recurring, pattern[:expected_day_of_month])
        end

        recurring.update!(
          last_occurrence_date: pattern[:last_occurrence_date],
          next_expected_date: recurring.schedule.next_occurrence_after(pattern[:last_occurrence_date]),
          occurrence_count: pattern[:occurrence_count],
          expected_amount_min: pattern[:expected_amount_min],
          expected_amount_max: pattern[:expected_amount_max],
          expected_amount_avg: pattern[:expected_amount_avg]
        )

        refresh_detected_typing(recurring, pattern)

        if fillable_category?(recurring)
          classification = Classifier.classify(name: pattern[:name] || pattern[:entries].first.name, entries: pattern[:entries])
          fill_blank_category(recurring, classification.category_id)
        end
      end

      # A still-unconfirmed detection suggestion retakes the typing and naming
      # the recognizer currently produces, so a series born before a classifier
      # or payee-extraction fix (a rail-named "PayPal" row typed bill) heals on
      # the next pass instead of carrying the stale shape until someone deletes
      # it by hand. Only detection's own unconfirmed output: a confirmed series
      # is the user's declaration, and `bill_type_pinned` -- stamped by the
      # series form whenever the user sets the type themselves -- outranks
      # detection either way. Income claims stay income; only obligations
      # re-take the bill/subscription typing.
      def refresh_detected_typing(recurring, pattern)
        return unless pattern[:amount].positive?
        return unless recurring.suggested? && !recurring.manual?
        return if recurring.matcher_hints.to_h["bill_type_pinned"] == true

        hints = recurring.matcher_hints.to_h
        if pattern[:merchant_id].nil? && pattern[:name].present?
          # The user's own name is never overwritten: only a name still
          # identical to the one detection originally wrote follows the new
          # one. The stored detected_name follows regardless, so the matcher
          # keeps reading the names the payee now answers to.
          recurring.name = pattern[:name] if recurring.name == hints["detected_name"]
          hints = hints.merge("detected_name" => pattern[:name])
        end

        classification = Classifier.classify(
          name: pattern[:name] || recurring.matcher_name,
          entries: pattern[:entries],
          account: pattern[:account_id] && Account.find_by(id: pattern[:account_id])
        )
        recurring.bill_type = classification.bill_type
        recurring.autopay = classification.autopay
        recurring.matcher_hints = hints
        recurring.save! if recurring.changed?
      end

      # A series' category is classified once, when detection creates it, so
      # transactions categorised afterwards never reached it. Fill a blank one
      # from what its transactions now carry; a category already on the series
      # (the user's, or an earlier fill) is never overwritten, and income stays
      # uncategorised as it is at creation.
      #
      # The series was loaded at the start of the run, so a category the user
      # saved since is not on this copy. The blank check is therefore repeated
      # in the UPDATE itself, against the row as it stands, and the write
      # touches nothing else. It runs after the bookkeeping update! so that
      # save never carries a category of its own.
      #
      # update_all also skips category_belongs_to_family, and a transaction's
      # category_id carries no ownership check of its own, so the id is
      # checked against the family here.
      def fill_blank_category(recurring, category_id)
        return if category_id.blank? || !fillable_category?(recurring)
        return unless family.categories.exists?(id: category_id)

        filled = RecurringTransaction
          .where(id: recurring.id, category_id: nil)
          .update_all(category_id: category_id, updated_at: Time.current)
        return unless filled == 1

        recurring.category_id = category_id
        recurring.clear_attribute_changes([ :category_id ])
      end

      def fillable_category?(recurring)
        recurring.category_id.blank? && !recurring.typed_income?
      end

      # The manual pass loads entries without their transactions, so the
      # category rides along as a selected column. Ties and the "most common"
      # rule match Classifier#modal_category_id.
      def modal_category_id(entries)
        entries.filter_map { |entry| entry.read_attribute("transaction_category_id") }
               .tally
               .max_by { |_category_id, count| count }
               &.first
      end

      # Scheduling reads recurrence_rules, not expected_day_of_month, so a
      # detected day shift must move the rule and regenerate future occurrences.
      def sync_monthly_rule_day(recurring, day)
        rules = recurring.recurrence_rules
        return unless rules.size == 1

        rule = rules.first
        return unless rule.frequency == "monthly" && rule.interval == 1
        return if rule.day_of_month.blank? || rule.day_of_month == RecurrenceRule::LAST
        return if rule.day_of_month == day

        rule.update!(day_of_month: day)
        # When the day column itself is about to change, the model's own
        # after_commit regenerates once on save. The explicit pass is only
        # for a rule that drifted out of agreement with an unchanged column.
        OccurrenceGenerator.new(recurring).regenerate_future! unless recurring.will_save_change_to_expected_day_of_month?
      end

      def create_suggested_series(pattern, scoped:)
        account = pattern[:account_id] && Account.find_by(id: pattern[:account_id])
        classification = Classifier.classify(
          name: pattern[:name] || pattern[:entries].first.name,
          entries: pattern[:entries],
          account: account
        )
        income = pattern[:amount].negative?

        series = family.recurring_transactions.new(
          identity_conditions(pattern, scoped: scoped).merge(
            amount: pattern[:amount],
            expected_amount_min: pattern[:expected_amount_min],
            expected_amount_max: pattern[:expected_amount_max],
            expected_amount_avg: pattern[:expected_amount_avg],
            expected_day_of_month: pattern[:expected_day_of_month],
            last_occurrence_date: pattern[:last_occurrence_date],
            next_expected_date: calculate_next_expected_date(pattern[:last_occurrence_date], pattern[:expected_day_of_month]),
            occurrence_count: pattern[:occurrence_count],
            status: "suggested",
            bill_type: income ? "income" : classification.bill_type,
            category_id: income ? nil : classification.category_id,
            autopay: income ? false : classification.autopay,
            manual: false,
            matcher_hints: pattern[:name] ? { "detected_name" => pattern[:name] } : {}
          )
        )

        apply_detected_schedule(series, pattern)
        series.save!
        series
      end

      # Detection writes the cadence it observed into rules when it is not
      # the implicit monthly shape, so a weekly lawn charge, a quarterly
      # contract and an annual renewal schedule the way the user would have
      # typed them. FrequencyPreset owns each rule shape and its anchor needs,
      # and next_expected_date follows the series' new cadence.
      def apply_detected_schedule(series, pattern)
        case pattern[:cadence]
        when :monthly then return
        when :weekly    then FrequencyPreset.apply(series, preset: "weekly",    weekday: pattern[:weekday])
        when :biweekly  then FrequencyPreset.apply(series, preset: "biweekly",  weekday: pattern[:weekday])
        when :quarterly then FrequencyPreset.apply(series, preset: "quarterly", day_of_month: series.expected_day_of_month)
        when :annual    then FrequencyPreset.apply(series, preset: "annual",
                            day_of_month: series.expected_day_of_month, month_of_year: pattern[:month_of_year])
        end

        series.next_expected_date = series.schedule.first_occurrence_after(pattern[:last_occurrence_date])
      end

      # Stable small variation stays one amount cluster; a CLEAR price change
      # beyond that used to fork a second series per price step. Detection's
      # version of a price rise instead claims the single claimable series
      # left on the identity: same cadence, same day of the month, with the
      # first new-price charge arrived shortly after the series' own last one.
      # A genuinely parallel tier stays a series of its own -- its dates
      # interleave this cluster's instead of following them -- and a series
      # dead for cycles before the new price started is a restart the user
      # has to deliberate about, not a rise to fold in. The guards below are
      # what keep each of those alive.
      def absorb_price_change(candidates, pattern)
        claimable = candidates.reject { |series| series.manual? || series.ended? || series.reference_only? }
        return false unless claimable.size == 1

        series = claimable.first
        # A rise keeps the series' kind: an inflow cluster never folds into
        # an outflow and reverse, whatever else about the dates may line up.
        return false unless series.amount.negative? == pattern[:amount].negative?
        return false unless cadence_matches?(series, pattern[:cadence])
        return false unless pattern[:first_occurrence_date] > series.last_occurrence_date
        return false if (pattern[:first_occurrence_date] - series.last_occurrence_date).to_i > absorb_price_gap_days(pattern[:cadence])
        return false unless Schedule.circular_day_distance(series.expected_day_of_month, pattern[:expected_day_of_month]) <= Schedule::DAY_MATCH_TOLERANCE

        update_claimed_series(series, pattern)
        # An accepted series earns the price-change record feeding its
        # intelligence; a suggestion just takes the newest price as its
        # current one, the price recorder skipping suggestions by design.
        unless series.suggested?
          RecurringPriceChange.create!(
            recurring_transaction: series,
            effective_on: pattern[:first_occurrence_date],
            previous_amount: series.amount,
            new_amount: pattern[:amount],
            currency: series.currency,
            source: :detected,
            entry: pattern[:entries].first
          )
        end
        series.update!(amount: pattern[:amount])
        true
      end

      # How long after the series' last own charge a new-price cluster may
      # still be the same series going up: roughly two charged cycles, since
      # a rise lands on the next billing day, not months after everything
      # else moved on.
      def absorb_price_gap_days(cadence)
        { weekly: 18, biweekly: 35, monthly: 76, quarterly: 228, annual: 400 }.fetch(cadence, 0)
      end

      # A series' own cadence, read through its rules: FrequencyPreset knows
      # both the names and the shapes, so it stays the single source of truth.
      # Series on shapes detection never writes (once, every N periods, two
      # day rules) or that the user typed themselves always decline.
      def cadence_matches?(series, cadence)
        series_cadence = {
          "monthly" => :monthly, "weekly" => :weekly, "biweekly" => :biweekly,
          "quarterly" => :quarterly, "annual" => :annual
        }.fetch(FrequencyPreset.detect(series).key, :none)

        series_cadence == cadence
      end

      # A second series for an already-taken identity is distinguished by
      # stamping the cluster's mean amount into dedup_scope.
      def identity_conditions(pattern, scoped:)
        {
          currency: pattern[:currency],
          account_id: pattern[:account_id],
          merchant_id: pattern[:merchant_id],
          name: pattern[:merchant_id].present? ? nil : pattern[:name],
          dedup_scope: scoped ? pattern[:expected_amount_avg].round(2).to_s("F") : ""
        }
      end

      def matching_entries_by_manual_recurring_id(recurring_transactions, lookback_months:)
        return {} if recurring_transactions.empty?

        lookback_date = lookback_months.months.ago.to_date
        currencies = recurring_transactions.map(&:currency).uniq
        account_ids = recurring_transactions.filter_map(&:account_id).uniq

        entries = family.entries
          .joins("INNER JOIN transactions ON transactions.id = entries.entryable_id AND entries.entryable_type = 'Transaction'")
          .where(entries: { entryable_type: "Transaction", currency: currencies })
          .where("entries.date >= ?", lookback_date)
          .select("entries.*, transactions.merchant_id AS transaction_merchant_id, transactions.category_id AS transaction_category_id")
          .order(date: :desc)

        # Legacy manual rows without account_id can match any account in the
        # family, so only push account filtering into SQL when every row is
        # account-scoped.
        if account_ids.any? && recurring_transactions.all? { |recurring| recurring.account_id.present? }
          entries = entries.where(entries: { account_id: account_ids })
        end

        candidate_entries = entries.to_a

        recurring_transactions.to_h do |recurring|
          [
            recurring.id,
            candidate_entries.select { |entry| manual_recurring_matches_entry?(recurring, entry) }
          ]
        end
      end

      def manual_recurring_matches_entry?(recurring, entry)
        # Identified by its note alone; the matcher tracks it, not name and day.
        return false if recurring.reference_only?
        return false unless entry.currency == recurring.currency
        return false if recurring.account_id.present? && entry.account_id != recurring.account_id
        # Anchor on the row's stable, user-set seed amount (not
        # expected_amount_avg, which the very corruption we're guarding
        # against here could already have skewed) so unrelated charges that
        # happen to share a merchant/day don't get averaged in (issue #2936
        # follow-up).
        return false unless RecurringTransaction.amount_within_variance_band?(entry.amount, recurring.amount)
        return false unless recurring.schedule.matches_day?(entry.date)

        if recurring.merchant_id.present?
          entry.read_attribute("transaction_merchant_id") == recurring.merchant_id
        else
          entry.name == recurring.matcher_name
        end
      end

      # An amount cluster's cadence: the dates vote band by band. At least ONE
      # gap between occurrences must sit inside a cadence's core band (the
      # posting drift around a nominal period), no gap may outstretch the
      # cadence's skip bound -- a wholly missed occurrence still reads as its
      # own cadence, but something that ran dead for cycles does not -- and a
      # shape check votes second: week-anchored cadences share a weekday,
      # month-anchored ones a day of the month, both on the circular calendar.
      # nil means the dates fit no schedule worth proposing.
      def classify_cadence(cluster)
        dates = cluster.map(&:date).sort
        gaps = dates.each_cons(2).map { |a, b| (b - a).to_i }
        return nil if gaps.empty?

        CADENCE_BANDS.each do |cadence, (core, skip_bound)|
          next unless gaps.any? { |gap| core.cover?(gap) }
          next unless skip_bound.nil? || gaps_fit_skip_bound?(gaps, skip_bound)

          next if %i[weekly biweekly].include?(cadence) && dates.map(&:wday).uniq.size > 1
          if %i[monthly quarterly annual].include?(cadence)
            next unless days_cluster_together?(dates.map(&:day), detection_day_tolerance(cadence, gaps))
          end

          return cadence
        end

        nil
      end

      # The month-anchored day window a cadence's clusters must close around
      # its own expected day. The strict payment window is the default; the
      # wider detection one is granted only when BOTH hold -- the cluster's
      # own cadence already came down as monthly, and the median gap itself
      # sits inside the monthly core band. Anything else keeps the historical
      # gate, so the loosening can never help a weekly run read as monthly (its
      # cadence resolves by weekday, and its gaps live in the weekly band, not
      # monthly's) or a burst of same-week charges grow into a "monthly".
      # Weekly and biweekly decide on their weekday: they keep the strict day
      # window unconditionally. Quarterly and annual likewise see stable
      # posting days in practice and are not part of the diagnosed drift.
      def detection_day_tolerance(cadence, gaps)
        return Schedule::DAY_MATCH_TOLERANCE unless cadence == :monthly

        monthly_core, = CADENCE_BANDS[:monthly]
        monthly_core.cover?(median(gaps)) ? DETECTION_DAY_TOLERANCE : Schedule::DAY_MATCH_TOLERANCE
      end

      # A recurring charge lands on the SAME day each month: every occurrence
      # must sit within the day tolerance of the expected day on the circular
      # calendar, comparing per-occurrence rather than on average so charges
      # scattered across the 5th, 10th and 15th never read as one recurring
      # "pattern". The tolerance defaults to the payment path's strict window
      # (2 days, which the matcher and price absorption also use); detection's
      # own posting-drift window is passed in by classify_cadence for
      # monthly-and-slower band votes only -- see DETECTION_DAY_TOLERANCE.
      def days_cluster_together?(days, tolerance = Schedule::DAY_MATCH_TOLERANCE)
        return false if days.empty?

        expected = calculate_expected_day(days)

        days.all? { |day| circular_distance(day, expected) <= tolerance }
      end

      # Circular day distance is owned by Schedule; kept as a private alias
      # for the clustering math above.
      def circular_distance(day1, day2)
        Schedule.circular_day_distance(day1, day2)
      end

      # Whether a cluster's gaps respect a cadence's skip bound: either every
      # gap sits inside it (the historical rule -- a wholly missed month still
      # reads as monthly, a series dead for whole cycles does not), or the
      # cluster shows exactly ONE lapse past it and demonstrably resumed
      # afterwards, with at least two further in-band gaps. One oversized gap
      # is a suspended-then-restarted subscription (a diagnosed real case: ten
      # years of monthly charges, one four-month lapse, current ever since);
      # two are a series that ran dead and occasionally repeats, which stays
      # out of every cadence. Liveness is the final judge either way: a series
      # whose last charge outlived LIVE_WITHIN_DAYS is not re-proposed no
      # matter how the gaps voted.
      def gaps_fit_skip_bound?(gaps, skip_bound)
        return true if gaps.all? { |gap| gap <= skip_bound }

        lapse_index = gaps.index { |gap| gap > skip_bound }
        return false unless gaps.count { |gap| gap > skip_bound } == 1

        gaps[(lapse_index + 1)..].count { |gap| gap <= skip_bound } >= 2
      end

      # Calculate the expected day based on the most common day
      # Uses circular rotation to handle month-wrapping sequences (e.g., [29, 30, 31, 1, 2])
      def calculate_expected_day(days)
        return days.first if days.size == 1

        # Convert to 0-indexed (0-30 instead of 1-31) for modular arithmetic
        days_0 = days.map { |d| d - 1 }

        # Find the rotation (pivot) that minimizes span, making the cluster contiguous
        # This handles month-wrapping sequences like [29, 30, 31, 1, 2]
        best_pivot = 0
        min_span = Float::INFINITY

        (0..30).each do |pivot|
          rotated = days_0.map { |d| (d - pivot) % 31 }
          span = rotated.max - rotated.min

          if span < min_span
            min_span = span
            best_pivot = pivot
          end
        end

        # Rotate days using best pivot to create contiguous array
        rotated_days = days_0.map { |d| (d - best_pivot) % 31 }.sort

        # Calculate median on rotated, contiguous array
        mid = rotated_days.size / 2
        rotated_median = if rotated_days.size.odd?
          rotated_days[mid]
        else
          # For even count, average and round
          ((rotated_days[mid - 1] + rotated_days[mid]) / 2.0).round
        end

        # Map median back to original day space (unrotate) and convert to 1-indexed
        original_day = (rotated_median + best_pivot) % 31 + 1

        original_day
      end

      # Calculate next expected date. Date math is owned by Schedule.
      def calculate_next_expected_date(last_date, expected_day)
        Schedule.new(expected_day_of_month: expected_day).next_occurrence_after(last_date)
      end
  end
end
