package main

// The tray and the window follow whether core answers (t-d280). One fact, corelink.Up, decides the tray's labels and what the window
// shows; the actions are fields so a test drives the watcher with fakes.

import (
	"sync"
	"time"
)

// watchEvery is the watcher's tick; with corelink.Up's 1 s timeout a change shows within 5 s.
const watchEvery = 3 * time.Second

// notRunningPage is the window's page while core does not answer. It carries no link, button or form: the app binds no native call
// a page can reach (t-2453), so Start canon lives in the tray.
const notRunningPage = `<!doctype html><meta charset="utf-8"><title>canon</title>
<body style="font:15px -apple-system,Segoe UI,sans-serif;display:grid;place-items:center;height:90vh;color:#555">
<div style="max-width:30em"><h2 style="color:#222">canon is not running</h2>
<p>Choose <b>Start canon</b> from the menu-bar or tray icon, or run <code>canon</code> in a terminal. This window returns to canon by itself when it answers.</p></div></body>`

// trayOrder is the tray menu's lines top to bottom; main builds the menu from it, so a test can pin the order.
var trayOrder = []string{trayVersion, traySeparator, trayOpen, trayClose, traySeparator, trayReload, traySeparator, trayStop}

const (
	trayVersion   = "version"
	traySeparator = "-"
	trayOpen      = "open"
	trayReload    = "reload" // replaces a frozen or blank window with a new one; no session ends (t-c7e2)
	trayClose     = "close"  // hides the window like the red button: the tray and every session stay
	trayStop      = "stop"   // Stop canon… while core answers, Start canon while it does not: the only way out of the app
)

// trayLabel is the tray's core item for a core that answers (up) or not.
func trayLabel(up bool) string {
	if up {
		return "Stop canon…"
	}
	return "Start canon"
}

type coreChange int

const (
	changeNone coreChange = iota
	changeDown            // core answered and no longer does
	changeUp              // core did not answer and now does
)

// coreChangeOf says what a tick saw. The app's own stop in progress is not a change: the app quits when it ends.
func coreChangeOf(wasUp, up, stopping bool) coreChange {
	switch {
	case stopping || wasUp == up:
		return changeNone
	case up:
		return changeUp
	default:
		return changeDown
	}
}

// coreWatcher polls corelink.Up and keeps the tray labels and the window in step with it. Its actions run on the tick's goroutine.
type coreWatcher struct {
	up          func() bool // does core answer now
	stopping    func() bool // the app's own Stop canon is running
	loading     func() bool // a load (launch, Open canon, Start canon) is running: it owns the window
	setLabels   func(up bool)
	showDown    func() // the not-running page, and the load marked failed so Open canon starts core
	showStart   func() // the Starting page
	showWindow  func() // show and focus a hidden window: only a user's own action does this
	freshWindow func() // replace the window with a new one on the Starting page
	load        func() // the checked start-and-attach; its caller ends it with settle
	mu          sync.Mutex
	wasUp       bool
	labeled     bool
	labeledUp   bool
}

// apply sets the tray labels when they differ from what is shown.
func (w *coreWatcher) apply(up bool) {
	w.mu.Lock()
	same := w.labeled && w.labeledUp == up
	w.labeled, w.labeledUp = true, up
	w.mu.Unlock()
	if !same {
		w.setLabels(up)
	}
}

// settle records the state a load ended in (core up, even when the check refused it: the error page stays) and labels the tray.
func (w *coreWatcher) settle() {
	up := w.up()
	w.mu.Lock()
	w.wasUp = up
	w.mu.Unlock()
	w.apply(up)
}

// tick is one look at core.
func (w *coreWatcher) tick() {
	if w.stopping() || w.loading() {
		return
	}
	up := w.up()
	w.mu.Lock()
	was := w.wasUp
	w.wasUp = up
	w.mu.Unlock()
	switch coreChangeOf(was, up, false) {
	case changeDown:
		w.showDown()
	case changeUp:
		w.load() // the window returns to the Cockpit; it is not shown or focused
	}
	w.apply(up)
}

// isUp is the state the tray shows.
func (w *coreWatcher) isUp() bool {
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.labeledUp
}

// start is the tray's Start canon: the same start as launch, with the window shown.
func (w *coreWatcher) start() {
	w.showWindow()
	w.showStart()
	w.load()
}

// reload is the tray's Reload window (t-c7e2): a new window, then the same start-and-attach as launch. It stops nothing.
func (w *coreWatcher) reload() {
	if w.stopping() {
		return
	}
	w.freshWindow()
	w.showWindow()
	w.load()
}

// run ticks until the app quits.
func (w *coreWatcher) run() {
	for range time.Tick(watchEvery) {
		w.tick()
	}
}
