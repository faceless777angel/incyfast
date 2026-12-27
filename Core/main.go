package main

/*
#include <stdint.h>
*/
import "C"

import (
    "bytes"
    "encoding/json"
    "errors"
    "runtime"
    "runtime/debug"
    "strings"
    "sync"
    "unsafe"

    "github.com/xtls/libxray/share"
    "github.com/xtls/xray-core/core"
    "github.com/xtls/xray-core/proxy/tun"
)

func main() {}

var session *core.Instance
var lifecycle sync.Mutex
var invalid = errors.New("unsupported server")

func safeSettings(v any) bool {
    switch x:=v.(type){
    case map[string]any:
        for k,val:=range x {
            switch strings.ToLower(k) {
            case "allowinsecure","insecure","skipcertverify":
                if val!=false{return false}
            case "certificatefile","keyfile","dialerproxy","proxysettings","pinnedpeercertsha256":
                return false
            }
            if !safeSettings(val){return false}
        }
    case []any:
        for _,it:=range x{if !safeSettings(it){return false}}
    }
    return true
}
func makeConfig(link string) ([]byte,error) {
    // The user selects exactly one endpoint. Never execute a subscription's
    // listeners, routing, remote files, logging policy or monitoring tasks.
    if len(link)==0||len(link)>65536||strings.ContainsAny(link,"\r\n\x00"){return nil,invalid}
    raw,err:=share.ConvertShareLinksToXrayJson(link,"")
    if err!=nil{return nil,invalid}
    var parsed struct{Outbounds []map[string]any}
    if json.Unmarshal(raw,&parsed)!=nil || len(parsed.Outbounds)!=1{return nil,invalid}
    out:=parsed.Outbounds[0]
    switch out["protocol"]{
    case "vless","vmess","trojan","shadowsocks":
    default:return nil,invalid
    }
    if !safeSettings(out){return nil,invalid}
    out["tag"]="exit"
    delete(out,"mux")
    return json.Marshal(map[string]any{
        "log":map[string]any{"loglevel":"none","access":"none","error":"none"},
        "inbounds":[]map[string]any{{
            "tag":"ios","protocol":"tun","settings":map[string]any{"name":"veya","mtu":1400},
        }},
        "outbounds":[]map[string]any{out},
    })
}
func stopLocked(){
    // Release waiting readers and writers before shutting down the IP stack.
    tun.AppleShutdown()
    if session!=nil{_ = session.Close();session=nil}
}
func start(link string) (id int64) {
    lifecycle.Lock()
    defer lifecycle.Unlock()
    if session!=nil{return 0}
    defer func(){if recover()!=nil{id=0};if id==0{stopLocked()}}()
    runtime.GOMAXPROCS(2)
    debug.SetMemoryLimit(30<<20)
    raw,err:=makeConfig(link)
    if err!=nil{return 0}
    cfg,err:=core.LoadConfig("json",bytes.NewReader(raw))
    if err!=nil{return 0}
    session,err=core.New(cfg)
    if err!=nil||session.Start()!=nil{return 0}
    return tun.AppleSerial()
}

//export VeyaStart
func VeyaStart(s *C.char) C.longlong {
    if s==nil{return 0}
    return C.longlong(start(C.GoString(s)))
}

//export VeyaStop
func VeyaStop(){
    lifecycle.Lock()
    defer lifecycle.Unlock()
    stopLocked()
}

//export VeyaSubmit
func VeyaSubmit(serial C.longlong, p unsafe.Pointer,n C.int) C.int {
    if p==nil||n<=0||n>65536{return 0}
    if tun.AppleSubmit(int64(serial),unsafe.Slice((*byte)(p),int(n))){return 1}
    return 0
}

//export VeyaReceive
func VeyaReceive(serial C.longlong,p unsafe.Pointer,n C.int) C.int {
    if p==nil||n<2050||n>65536{return 0}
    return C.int(tun.AppleReceive(int64(serial),unsafe.Slice((*byte)(p),int(n))))
}
