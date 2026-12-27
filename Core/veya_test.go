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

// Exercise both directions of the actual Xray TUN stack without contacting a
// server. The local stack itself answers ICMP echo on documentation addresses.
func TestLocalStack(t *testing.T) {
    id := start(sample)
    if id==0 { t.Fatal("could not start TUN") }
    defer VeyaStop()
    for _,ip:=range [][]byte{
        {0x45,0,0,28,0,0,0,0,64,1,0,0,10,88,0,2,192,0,2,1,8,0,0,0,0,1,0,1},
        {0x60,0,0,0,0,8,58,64,
            0xfd,0x70,0x76,0x65,0x79,0x61,0,0,0,0,0,0,0,0,0,2,
            0x20,1,0x0d,0xb8,0,0,0,0,0,0,0,0,0,0,0,1,
            128,0,0,0,0,1,0,2},
    } {
        frame:=append([]byte{0,byte(len(ip))},ip...)
        if !tun.AppleSubmit(id,frame){t.Fatal("could not submit packet")}
        result:=make(chan []byte,1)
        go func(){
            dst:=make([]byte,65536)
            count:=tun.AppleReceive(id,dst)
            result<-dst[:count]
        }()
        select{
        case got:= <-result:
            if len(got)!=len(frame) || got[2]>>4!=ip[0]>>4{t.Fatal("unexpected IP response")}
            if ip[0]>>4==4 && got[22]!=0 {t.Fatal("IPv4 echo")}
            if ip[0]>>4==6 && got[42]!=129 {t.Fatal("IPv6 echo")}
        case <-time.After(3*time.Second):
            t.Fatal("TUN round trip timed out")
        }
    }
}
