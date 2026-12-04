// Windows service IPC is restricted to SYSTEM and elevated local administrators.
package main

import (
	"encoding/json"
	"github.com/Microsoft/go-winio"
	"github.com/sergeybase18-coder/vne-vpn/native/core/vnecore"
	"golang.org/x/sys/windows/svc"
	"io"
	"net"
	"os"
	"sync"
	"time"
)

type service struct{}
type message struct {
	Method  string `json:"method"`
	Payload string `json:"payload"`
}

func listen(done <-chan struct{}) error {
	l, err := winio.ListenPipe(`\\.\pipe\VNE-VPN-v1`, &winio.PipeConfig{SecurityDescriptor: "D:P(A;;GA;;;SY)(A;;GA;;;BA)", MessageMode: false, InputBufferSize: 65536, OutputBufferSize: 65536})
	if err != nil {
		return err
	}
	defer l.Close()
	go func() { <-done; l.Close() }()
	// Bound concurrent IPC requests. Every connection has a deadline and a size
	// limit; no TCP listener or unprivileged user can control the service.
	slots := make(chan struct{}, 8)
	var workers sync.WaitGroup
	defer workers.Wait()
	for {
		c, err := l.Accept()
		if err != nil {
			return err
		}
		select {
		case slots <- struct{}{}:
		default:
			c.Close()
			continue
		}
		workers.Add(1)
		go func(c net.Conn) {
			defer workers.Done()
			defer func() { <-slots }()
			defer c.Close()
			c.SetDeadline(time.Now().Add(2 * time.Minute))
			var m message
			if json.NewDecoder(io.LimitReader(c, 1048576)).Decode(&m) != nil {
				return
			}
			reply := vnecore.Handle(m.Method, m.Payload)
			io.WriteString(c, reply+"\n")
		}(c)
	}
}
func (service) Execute(args []string, requests <-chan svc.ChangeRequest, changes chan<- svc.Status) (bool, uint32) {
	changes <- svc.Status{State: svc.StartPending}
	vnecore.Handle("recover", "{}")
	done := make(chan struct{})
	finished := make(chan error, 1)
	go func() { finished <- listen(done) }()
	changes <- svc.Status{State: svc.Running, Accepts: svc.AcceptStop | svc.AcceptShutdown}
	for {
		select {
		case r := <-requests:
			switch r.Cmd {
			case svc.Interrogate:
				changes <- r.CurrentStatus
			case svc.Stop:
				changes <- svc.Status{State: svc.StopPending}
				var reply struct {
					OK bool `json:"ok"`
				}
				json.Unmarshal([]byte(vnecore.Handle("stop", "{}")), &reply)
				if !reply.OK {
					changes <- svc.Status{State: svc.Running, Accepts: svc.AcceptStop | svc.AcceptShutdown}
					continue
				}
				close(done)
				return false, 0
			case svc.Shutdown:
				// Preserve an active persistent policy across OS shutdown. It
				// must not silently open networking before the owner reconnects.
				changes <- svc.Status{State: svc.StopPending}
				close(done)
				return false, 0
			}
		case <-finished:
			return false, 1
		}
	}
}
func main() {
	if len(os.Args) > 1 && os.Args[1] == "-clear-guard" {
		response := vnecore.Handle("stop", "{}")
		var reply struct {
			OK bool `json:"ok"`
		}
		json.Unmarshal([]byte(response), &reply)
		os.Stdout.WriteString(response + "\n")
		if !reply.OK {
			os.Exit(1)
		}
		return
	}
	if len(os.Args) > 1 && os.Args[1] == "-console" {
		done := make(chan struct{})
		_ = listen(done)
		return
	}
	_ = svc.Run("VNEVpn", service{})
}
