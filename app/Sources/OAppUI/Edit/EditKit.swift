// OAppUI — Spec 11 §2, what edit mode's focused regions are (its pieces moved into the kit, Kit/Pieces.swift).

import AppKit
import OApp

/// Spec 11 §2, "Keys" — a view that, with the focus, takes the arrows and
/// the delete keys in edit mode: "a focused cue grid, canvas, or list in the
/// workspace or the inspector". `KeyTap` reads it.
@MainActor
protocol EditFocus: NSView {}
