// Author: by zt

package main

import (
	"log"

	"github.com/egoist/mygo"
	"github.com/egoist/mygo/ui"
)

func main() {
	root, err := defaultDataRoot()
	if err != nil {
		log.Fatal(err)
	}
	application := newApp(newSystem(), execRunner{}, root)
	mygo.App.WhenReady(func() {
		win := mygo.NewWindow(mygo.WindowOptions{
			Title:     "苏打清理 iOS 设备管理",
			Width:     960,
			Height:    780,
			MinWidth:  780,
			MinHeight: 680,
			Content:   ui.View(application.view),
		})
		application.post = func(fn func()) {
			win.Update(fn)
		}
		application.async = func(fn func()) {
			go fn()
		}
		application.frame = win.Invalidate
		application.closeFn = win.Close
		win.Update(application.refreshAsync)
	})
	if err := mygo.App.Run(); err != nil {
		log.Fatal(err)
	}
}
