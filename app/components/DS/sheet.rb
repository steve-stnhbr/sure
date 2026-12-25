# `DS::Sheet` is the bottom-anchored member of the dialog family: its panel
# docks to the viewport's bottom edge, full width, with only the top corners
# rounded -- the platform bottom-sheet shape. Everything else is inherited
# from `DS::Dialog`: the same native `<dialog>`, the same
# `dialog_controller.js` (`DS--dialog` film: auto-open, focus trap,
# click-outside, Esc-to-close), the same header/close button and the same
# Turbo-frame wrapper, so opening and closing behavior is bit-for-bit the
# dialog's. Only the two geometry methods differ.
#
# Nothing in the app anchored a dialog to the bottom before this primitive:
# `modal` centers, `responsive` keeps centering below `lg` and the plain
# `drawer` goes full height on a phone, so the money-at-a-glance mobile sheet
# was the place where the shape was first needed. Like the dialog, this
# component adds no CSS files: the geometry is utility classes that live
# inside this template alone.
class DS::Sheet < DS::Dialog
  # A slimmer surface than the dialog: no width/responsive/variant knobs,
  # because a sheet is always full-width and bottom-docked. `frame:` names the
  # Turbo frame the sheet is fetched into, exactly like DS::Dialog.
  def initialize(auto_open: true, reload_on_close: false, frame: "sheet", disable_frame: false, content_class: nil, disable_click_outside: false, scrollable: true, **opts)
    super(
      auto_open: auto_open,
      reload_on_close: reload_on_close,
      frame: frame,
      disable_frame: disable_frame,
      content_class: content_class,
      disable_click_outside: disable_click_outside,
      scrollable: scrollable,
      **opts
    )
  end

  # Anchored at the bottom, centered horizontally. The transparent gap above
  # the panel is where a click closes the sheet, the same backdrop behavior
  # a dialog has around its centered panel.
  def dialog_outer_classes
    "flex h-full w-full items-end justify-center"
  end

  # Full width, rounded top corners only, and one viewport-relative height cap
  # instead of the dialog's width presets: a sheet must never cover the whole
  # phone, so the sheet's own rows scroll inside it.
  def dialog_inner_classes
    class_names(
      "flex flex-col bg-container rounded-t-xl shadow-border-xs w-full max-h-[85dvh]",
      content_class
    )
  end
end
