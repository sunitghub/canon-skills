//go:build !darwin

package main

// Windows and Linux: a hidden window already leaves the taskbar; the tray icon remains.
func hideFromDock() {}

func showInDock() {}
