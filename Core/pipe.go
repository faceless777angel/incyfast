package tun

import (
    "encoding/binary"
    "errors"
    "io"
    "sync"
    "sync/atomic"
)

// Packet ownership never crosses the Go / Swift boundary. Each frame has
// an unsigned two-byte length in network byte order, followed by one IP packet.
const frameLimit = 2048
type frame struct { size int; body [frameLimit]byte }
var frames = sync.Pool{New: func() any { return new(frame) }}

type applePipe struct {
    fromOS, toOS chan *frame
    done chan struct{}
    once sync.Once
    serial int64
}
var current atomic.Pointer[applePipe]
var epoch atomic.Int64

func NewTun(_ *Config) (Tun, error) {
    t := &applePipe{
        fromOS: make(chan *frame, 128), toOS: make(chan *frame, 128),
        done: make(chan struct{}), serial: epoch.Add(1),
    }
    if !current.CompareAndSwap(nil,t) { return nil, errors.New("tunnel busy") }
    return t,nil
}
func (t *applePipe) Start() error { return nil }
func (t *applePipe) Name() (string,error) { return "veya",nil }
func (t *applePipe) Index() (int,error) { return 0, errors.New("managed by iOS") }
func (t *applePipe) Close() error {
    t.once.Do(func(){close(t.done);current.CompareAndSwap(t,nil)})
    return nil
}
func (t *applePipe) ReadPacket(dst []byte) ([]byte,error) {
    select {
    case <-t.done: return nil,io.EOF
    case f:= <-t.fromOS:
        n:=copy(dst,f.body[:f.size])
        ok:=n==f.size
        frames.Put(f)
        if !ok{return nil,io.ErrShortBuffer}
        return dst[:n],nil
    }
}
func (t *applePipe) WritePacket(header,payload []byte) error {
    n:=len(header)+len(payload)
    if n==0 || n>frameLimit{return io.ErrShortBuffer}
    f:=frames.Get().(*frame)
    f.size=n
    copy(f.body[:],header)
    copy(f.body[len(header):],payload)
    select {
    case <-t.done: frames.Put(f);return io.ErrClosedPipe
    case t.toOS<-f: return nil
    }
}
func AppleSerial() int64 {
    if p:=current.Load();p!=nil{return p.serial}
    return 0
}
func AppleShutdown() { if p:=current.Load();p!=nil{_ = p.Close()} }
func AppleSubmit(serial int64,b []byte) bool {
    p:=current.Load()
    if p==nil || p.serial!=serial{return false}
    for len(b)>0 {
        if len(b)<2{return false}
        n:=int(binary.BigEndian.Uint16(b))
        b=b[2:]
        if n<1||n>frameLimit||len(b)<n{return false}
        f:=frames.Get().(*frame)
        f.size=n
        copy(f.body[:],b[:n])
        b=b[n:]
        select {
        case p.fromOS<-f:
        case <-p.done: frames.Put(f);return false
        }
    }
    return true
}

// Wait for the first response without a timer. Drain ready packets only,
// so an isolated request is never delayed in order to fill a batch.
func AppleReceive(serial int64,dst []byte) int {
    p:=current.Load()
    if p==nil || p.serial!=serial{return 0}
    pos:=0
    var f *frame
    for len(dst)-pos>=frameLimit+2 {
        if pos==0{
            select{case <-p.done:return 0;case f= <-p.toOS:}
        }else{
            select{case <-p.done:return 0;case f= <-p.toOS:default:return pos}
        }
        binary.BigEndian.PutUint16(dst[pos:],uint16(f.size))
        pos+=2
        pos+=copy(dst[pos:],f.body[:f.size])
        frames.Put(f)
    }
    return pos
}
