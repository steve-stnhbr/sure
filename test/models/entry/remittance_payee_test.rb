require "test_helper"

class Entry::RemittancePayeeTest < ActiveSupport::TestCase
  test "the structured PayPal remittance names the payee, storefront domain stripped" do
    assert_equal "NETFLIX", Entry::RemittancePayee.payee([ "PP.4843.PP . NETFLIX.COM, Ihr Einkauf bei NETFLIX.COM" ])
    assert_equal "SPOTIFY", Entry::RemittancePayee.payee([ "End-to-End-Ref", "PP.9.PP . SPOTIFY, Ihr Einkauf bei SPOTIFY" ])
  end

  test "free text never names a payee" do
    assert_nil Entry::RemittancePayee.payee([ "Ihr Einkauf bei einem Fachhandel" ])
    assert_nil Entry::RemittancePayee.payee([])
    assert_nil Entry::RemittancePayee.payee([ "PP. ABC" ])
  end

  test "effective_name keeps the counterparty unless the rail's structure names a payee" do
    rail = "PayPal (Europe) S.a.r.l. et Cie, S.C.A."
    assert_equal rail, Entry::RemittancePayee.effective_name(
      counterparty: rail, remittance_lines: [ "Danke fuer Ihren Einkauf" ]
    )
    assert_equal "SPOTIFY", Entry::RemittancePayee.effective_name(
      counterparty: rail, remittance_lines: [ "PP.9.PP . SPOTIFY, Ihr Einkauf bei SPOTIFY" ]
    )
    assert_equal "Stadtwerke Muenchen", Entry::RemittancePayee.effective_name(
      counterparty: "Stadtwerke Muenchen", remittance_lines: [ "whatever the note says" ]
    )
  end

  test "entry_lines splits an entry's notes into prepared lines" do
    entry = Entry.new(notes: " Zeile 1 \n\n  Zeile 2 ")
    assert_equal [ "Zeile 1", "Zeile 2" ], Entry::RemittancePayee.entry_lines(entry)
    assert_equal [], Entry::RemittancePayee.entry_lines(Entry.new)
  end

  test "aggregator_counterparty matches the rail's spellings only" do
    assert Entry::RemittancePayee.aggregator_counterparty?("PayPal (Europe) S.a.r.l. et Cie, S.C.A.")
    assert Entry::RemittancePayee.aggregator_counterparty?("PAYPAL EUROPE")
    # A PayPal-prefixed POS descriptor matches the rail too -- only the
    # structured remittance then decides the payee, and without one the
    # descriptor stays as it is.
    assert Entry::RemittancePayee.aggregator_counterparty?("PAYPAL *APPLE 1234 STORE")
    assert_not Entry::RemittancePayee.aggregator_counterparty?("Stadtwerke Muenchen")
    assert_not Entry::RemittancePayee.aggregator_counterparty?("XPAYPAL")
    assert_not Entry::RemittancePayee.aggregator_counterparty?("")
  end
end
