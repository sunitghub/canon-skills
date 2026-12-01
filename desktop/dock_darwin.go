package main

import "github.com/wailsapp/wails/v3/pkg/services/dock"

// The dock helper is used directly, never registered as a Service, so the page gets no binding to it. Its calls wait
// on the main thread: call these from a goroutine.
var dk = dock.New()

// hideFromDock takes the hidden app out of the Dock and the menu bar; only its menu-bar icon remains.
func hideFromDock() { dk.HideAppIcon() }

func showInDock() { dk.ShowAppIcon() }
