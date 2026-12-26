class Entry::RemittancePayee
  # Payment aggregators the bank names as the counterparty of every purchase
  # they route: PayPal SEPA collections all run through "PayPal (Europe)
  # S.a.r.l." no matter who was actually paid. The counterparty identifies
  # the rail, never the payee, so a whole family's subscriptions collapse into
  # one undetectable "PayPal" group unless the payee is read out of the
  # structured remittance instead.
  AGGREGATOR_COUNTERPARTY = /\APayPal\b/i

  # The payee inside a PayPal SEPA collection's remittance, which reads
  # "PP.<ref>.PP . <Payee>, Ihr Einkauf bei <Payee>" (the closing clause is
  # locale-specific). Only this exact, aggregator-authored structure is
  # trusted as a payee -- free POS text stays subject to the known-merchant
  # rules of the import processors, so #2935's stance against inventing
  # merchants from noise is unchanged.
  PAYPAL_REMITTANCE_PAYEE = /\APP\.\d+\.PP\s*\.\s*(?<payee>[^,;|]+)/i

  # A payee name that only exists as a storefront domain ("NETFLIX.COM")
  # groups with the brand's other payment lines once the domain is dropped.
  DOMAIN_SUFFIX = /\.(?:com|de|eu|net|org)\z/i

  # A payee shorter than three letters is residue, not a name.
  MIN_PAYEE_LETTERS = 3

  class << self
    # True when the counterparty is an aggregator rail rather than the payee
    # who was actually paid.
    def aggregator_counterparty?(value)
      value.to_s.match?(AGGREGATOR_COUNTERPARTY)
    end

    # The real payee a structured aggregator remittance names, or nil when the
    # lines carry no such structure. `remittance_lines` are the movement's
    # note lines, already split into individual lines.
    def payee(remittance_lines)
      Array.wrap(remittance_lines).each do |line|
        match = line.to_s.strip.match(PAYPAL_REMITTANCE_PAYEE)
        next unless match

        payee = match[:payee].strip.sub(DOMAIN_SUFFIX, "")
        return payee if payee.gsub(/[^\p{L}]/, "").length >= MIN_PAYEE_LETTERS
      end

      nil
    end

    # The name a banked movement answers to: its counterparty, unless that is
    # an aggregator rail whose structured remittance names the real payee. The
    # counterparty only stays when the remittance says nothing useful.
    def effective_name(counterparty:, remittance_lines:)
      return counterparty unless aggregator_counterparty?(counterparty)

      payee(remittance_lines) || counterparty
    end

    # The note lines of an already-imported entry, the identifier's source for
    # the same structure the import processors read from the provider payload.
    def entry_lines(entry)
      entry.notes.to_s.split("\n").map(&:strip).reject(&:blank?)
    end
  end
end
