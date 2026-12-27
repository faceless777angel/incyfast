package main

import (
    "bytes"
    "testing"
    "time"
    "github.com/xtls/xray-core/proxy/tun"
)

const sample = "trojan://unit-test@example.invalid:443?security=tls&sni=example.invalid#Test"
func TestOnlyOneExit(t *testing.T) {
    for _,bad:=range []string{"",sample+"\n"+sample,"https://example.invalid","{}"} {
        if _,err:=makeConfig(bad);err==nil{t.Fatal("accepted bad profile")}
    }
    for _,link:=range []string{sample,"vless://11111111-1111-4111-8111-111111111111@example.invalid:443?type=tcp&security=tls&sni=example.invalid#Demo"}{
        cfg,err:=makeConfig(link)
        if err!=nil||!bytes.Contains(cfg,[]byte("\"protocol\":\"tun\"")){t.Fatal("endpoint conversion failed")}
        if bytes.Contains(cfg,[]byte("observatory")){t.Fatal("unexpected monitors")}
        if start(link)==0 {t.Fatal("start failed")}
        VeyaStop()
        if tun.AppleSerial()!=0{t.Fatal("stale tunnel")}
    }
}
func TestBatch(t *testing.T){
    p,err:=tun.NewTun(nil)
    if err!=nil{t.Fatal(err)}
    defer p.Close()
    id:=tun.AppleSerial()
    batch:=[]byte{0,3,69,1,2,0,4,96,2,3,4}
    if tun.AppleSubmit(id,[]byte{2,1,0})||tun.AppleSubmit(id+1,batch)||!tun.AppleSubmit(id,batch){t.Fatal("input")}
    buf:=make([]byte,65536)
    for _,want:=range [][]byte{batch[2:5],batch[7:]}{
        got,e:=p.ReadPacket(buf)
        if e!=nil||!bytes.Equal(got,want){t.Fatal("ordering")}
        if p.WritePacket(want[:1],want[1:])!=nil{t.Fatal("write")}
    }
    n:=tun.AppleReceive(id,buf)
    if !bytes.Equal(buf[:n],batch){t.Fatal("round trip")}
    done:=make(chan int,1)
    go func(){done<-tun.AppleReceive(id,buf)}()
    p.Close()
    select{case n:= <-done: if n!=0{t.Fatal("unexpected data")};case <-time.After(time.Second):t.Fatal("shutdown blocked")}
}
