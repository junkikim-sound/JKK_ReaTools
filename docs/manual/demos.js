
const labs={
 variator:[['var','Variator','마음에 드는 소리만 잠그기','예시 듣기로 원본과 후보 4개를 차례로 들어 보세요. 마음에 드는 번호를 누르고 Randomize를 누르면 금색으로 잠근 후보는 그대로 두고 나머지만 바꿉니다.']],
 loop:[['loop','Loopmaker','루프의 이음새 다듬기','예시 듣기를 누르고 Crossfade를 늘려 보세요. 두 줄이 겹치는 구간에서 앞 소리가 작아지고 다음 소리가 커집니다. 흰 선이 높을수록 그 조각의 음량이 큽니다.'],['seq','Sequencer','세 가지 타격음 배열하기','Polyphony를 1에서 3으로 올려 보세요. 낮은 북, 나무, 금속 소리의 파형이 서로 다른 색으로 표시됩니다. 파형이 위아래로 겹치는 곳에서 앞 소리의 잔향을 들어 보세요.']],
 xy:[['xy','XY Pad','소리의 위치와 밝기 조절하기','예시 듣기를 누르고 점을 좌우로 끌어 소리의 위치를 바꿔 보세요. 위로 끌면 더 밝게 들립니다. Radius와 Speed를 함께 올리면 점이 스스로 움직입니다.']],
 split:[['dyn','Dynamic Split','무음에서 나누기','Min Length를 늘려 짧은 쉼이 있는 두 소리가 한 조각으로 묶이는지 확인하세요. Threshold를 높이면 작은 소리가 잘릴 수 있습니다. 금색 선은 각 조각에서 소리가 가장 큰 지점입니다.']]
}
let labSession=null,demoAudio
function attachLab(p){
 const entries=labs[p.id]
 if(!entries)return
 const wrap=document.createElement('section')
 wrap.className='lab'
 wrap.setAttribute('aria-label','직접 해보기')
 wrap.innerHTML=`<div class="labHead">${icon('audio')}<strong>직접 해보기</strong><div class="labTabs">${entries.length===1?entries[0][1]:''}</div></div><div class="labMount"></div>`
 ;(main.querySelector('figure')||main.querySelector('.lead')||main.querySelector('h1')||main.querySelector('.crumb')).after(wrap)
 const tabs=wrap.querySelector('.labTabs'),mount=wrap.querySelector('.labMount')
 let session=null,chosen=entries[0][0]
 function show(key,reset=false){
  if(session&&key===chosen&&!reset)return
  session?.destroy()
  chosen=key
  tabs.querySelectorAll('button').forEach(b=>b.setAttribute('aria-pressed',b.value===key))
  session=createExercise(mount,entries.find(a=>a[0]===key),()=>show(key,true))
 }
 if(entries.length>1)for(const [key,label] of entries){
  const b=document.createElement('button')
  b.value=key;b.textContent=label;b.onclick=()=>show(key)
  tabs.append(b)
 }
 show(chosen)
 labSession={
  select(key){show(key);return wrap},
  stop(){session?.pause()},
  resume(){session?.resume()},
  destroy(){session?.destroy()}
 }
}
function createExercise(root,[type,name,title,hint],restart){
 root.innerHTML=`<strong class="labTitle">${title}</strong><p>${hint}</p>
 <div class="labPlot"><canvas role="img" aria-label="${name} 예시"></canvas><div class="labCursor" hidden></div></div>
 <div class="labInfo"></div><div class="labTransport"><button class="labPlay">▶ 예시 듣기</button><button class="labReset">초기화</button></div>
 <div class="labOptions"></div><div class="labForm"></div>
 <small class="labNote">브라우저에서 만든 예시 소리입니다. REAPER 프로젝트와 원본 파일은 바뀌지 않습니다.</small>`
 const q=s=>root.querySelector(s),canvas=q('canvas'),ctx=canvas.getContext('2d')
 const form=q('.labForm'),info=q('.labInfo'),options=q('.labOptions'),play=q('.labPlay'),cursor=q('.labCursor')
 q('.labReset').onclick=restart
 const v={},inputs={},clamp=(x,a=0,b=1)=>Math.max(a,Math.min(b,x))
 const teal='#46c7ed',blue='#949ffc',gold='#e3db8e',muted='#acb7c2',ink='#10161c',colors=[teal,blue,'#e3db8e']
 let render,sound,animated,raf=0,playing=null,refresh=0,token=0,paused=false,dead=false,width,height=type==='xy'?230:164
 const tau=2*Math.PI,sr=16000
 function node(parent,tag,text,cls){
  const el=document.createElement(tag)
  if(text)el.textContent=text
  if(cls)el.className=cls
  parent.append(el)
  return el
 }
 function button(parent,label,fn){
  const b=node(parent,'button',label);b.onclick=fn;return b
 }
 function slider(k,label,min,max,step,value,unit=''){
  const l=node(form,'label'),h=node(l,'span',label),o=node(h,'output'),el=node(l,'input')
  el.type='range';el.setAttribute('aria-label',label)
  Object.assign(el,{min,max,step,value})
  inputs[k]=el
  el.sync=()=>{v[k]=+el.value;o.textContent=el.value+unit;el.style.setProperty("--fill",100*(+el.value-el.min)/((el.max-el.min)||1)+"%")}
  el.oninput=()=>{el.sync();update(k)}
  el.oncontextmenu=e=>{e.preventDefault();el.value=type==='xy'&&k==='speed'?.4:value;el.oninput()}
  el.sync()
  return el
 }
 function choice(k,label,items,start=0){
  const l=node(form,'label',label),el=node(l,'select')
  items.forEach(t=>node(el,'option',t))
  el.selectedIndex=v[k]=start
  inputs[k]=el
  el.onchange=()=>{v[k]=el.selectedIndex;update(k)}
  return el
 }
 function check(k,label,value=false){
  const l=node(form,'label',null,'labCheck'),el=node(l,'input')
  el.type='checkbox';el.checked=v[k]=value
  node(l,'span',label);el.onchange=()=>{v[k]=el.checked;update(k)}
 }
 function rect(x,y,w,h,col){ctx.fillStyle=col;ctx.fillRect(x,y,w,h)}
 function line(x,y,X,Y,col){
  ctx.strokeStyle=col;ctx.beginPath();ctx.moveTo(x,y);ctx.lineTo(X,Y);ctx.stroke()
 }
 function text(str,x,y,col=muted,align='left'){
  ctx.fillStyle=col;ctx.textAlign=align;ctx.font='12px "Segoe UI",sans-serif';ctx.fillText(str,x,y)
 }
 function dot(x,y,r,col){
  ctx.fillStyle=col;ctx.beginPath();ctx.arc(x,y,r,0,tau);ctx.fill()
 }
 function grid(n=8){
  rect(0,0,width,height,ink)
  for(let i=1;i<n;i++)rect(Math.round(width*i/n),0,1,height,'#202b34')
 }
 function random(seed){
  return ()=>{seed=(Math.imul(seed,1664525)+1013904223)>>>0;return seed/4294967296}
 }
 function resize(){
  if(dead||!canvas.clientWidth)return
  width=canvas.clientWidth
  const dpr=Math.min(devicePixelRatio||1,3)
  canvas.width=Math.round(width*dpr);canvas.height=Math.round(height*dpr);canvas.style.height=height+'px'
  ctx.setTransform(dpr,0,0,dpr,0,0)
  render()
 }
 function update(key){
  if(type!=='xy'&&(playing||refresh)){
   stop()
   play.textContent='■ 정지'
   play.setAttribute('aria-pressed','true')
   refresh=setTimeout(()=>{
    refresh=0
    if(!paused&&!dead&&root.isConnected)startAudio()
   },150)
  }
  render(key)
 }
 function stop(){
  clearTimeout(refresh);refresh=0
  token++
  if(playing){
   const {gain,source,ac}=playing
   gain.gain.setTargetAtTime(0,ac.currentTime,.006)
   source.onended=null;source.stop(ac.currentTime+.04)
  }
  playing=null;cursor.hidden=true
  play.textContent='▶ 예시 듣기';play.setAttribute('aria-pressed','false')
 }
 function buffer(ac,seconds,channels=1){
  return ac.createBuffer(channels,Math.max(1,Math.round(seconds*sr)),sr)
 }
 function sourceFrom(ac,b,repeat=false){
  const source=ac.createBufferSource()
  source.buffer=b;source.loop=repeat
  return {source,duration:b.duration}
 }
 function strike(t,d,freq,kind=0){
  const a=tau*freq*t
  const env=Math.min(1,t*300,(d-t)*100)*Math.exp(-3.3*t/d)
  return env*(Math.sin(a)+.38*Math.sin(a*(kind===1?2.76:2.01))+.25*Math.cos(a*4.18)*Math.exp(-19*t))
 }
 play.onclick=()=>playing||refresh?stop():startAudio()
 async function startAudio(){
  const id=++token
  try{
   const ac=demoAudio??=new (window.AudioContext||window.webkitAudioContext)()
   if(ac.state!=='running')await ac.resume()
   if(dead||paused||id!==token)return
   const sample=sound(ac),gain=ac.createGain()
   gain.gain.value=0
   const out=sample.output||sample.source
   out.connect(gain);gain.connect(ac.destination)
   const start=ac.currentTime
   gain.gain.setValueAtTime(0,start);gain.gain.linearRampToValueAtTime(.42,start+.018)
   playing={...sample,ac,gain,start}
   sample.source.onended=()=>{if(playing?.source===sample.source)stop()}
   sample.source.start(start)
   play.textContent='■ 정지';play.setAttribute('aria-pressed','true')
   run()
  }catch(e){
   stop()
   q('.labNote').textContent='예시 소리를 재생할 수 없습니다. 브라우저에서 파일을 열고 다시 눌러 주세요. 소리 없이도 그래프를 조절할 수 있습니다.'
  }
 }
 function run(){
  if(!raf&&!paused&&!dead)raf=requestAnimationFrame(frame)
 }
 function frame(t){
  raf=0
  if(dead||paused||!root.isConnected)return
  const moving=animated?.(t)
  if(playing&&playing.duration){
   const pos=(playing.ac.currentTime-playing.start)%playing.duration/playing.duration
   cursor.hidden=false;cursor.style.left=(100*pos)+'%'
  }
  if(moving||playing)run()
 }
  if(type==='var'){
  let seed=11,events=[],span=0
  node(options,'span','후보 잠금')
  const locked=new Map(),numbers=node(options,'div',null,'lockRow')
  const count=slider('count','Variations',0,12,1,4,'개')
  slider('gap','Gap',0,10,.1,.5,'초')
  slider('vol','Volume ±',0,24,.5,3,' dB')
  slider('pan','Pan ±',0,100,1,30,'%')
  slider('pitch','Pitch ±',0,24,.5,2,' st')
  slider('rate','Playrate ±',0,75,1,10,'%')
  button(q('.labTransport'),'Randomize',()=>{seed+=107;update()})
  function candidate(i){
   const r=random(Math.imul(73856093,i)+Math.imul(83492791,seed))
   const delta=max=>(r()*2-1)*max
   return {vol:delta(v.vol),pan:delta(v.pan)/100,pitch:delta(v.pitch),rate:1+delta(v.rate)/100}
  }
  render=()=>{
   count.min=Math.max(0,...locked.keys());count.sync()
   events=[];span=0
   for(let i=0;i<=v.count;i++){
    const a=i===0?{pitch:0,pan:0,rate:1,vol:0}:locked.get(i)||candidate(i)
    const d=.68/a.rate
    events.push({...a,d,t:span})
    span+=d+(i<v.count?v.gap:0)
   }
   while(numbers.children.length>v.count)numbers.lastChild.remove()
   while(numbers.children.length<v.count){
    const i=numbers.children.length+1
    const b=button(numbers,String(i).padStart(2,'0'),()=>{
     if(locked.has(i))locked.delete(i)
     else locked.set(i,candidate(i))
     update()
    })
    b.setAttribute('aria-label',i+'번 잠금')
   }
   options.hidden=!v.count
   grid()
   text(v.count?'원본 → 후보':'원본',10,20)
   text('팬  ↑ 왼쪽   ↓ 오른쪽',width-10,20,muted,'right')
   line(0,82,width,82,'#485362')
   const scale=width/span
   events.forEach(({d,t,vol,pan,rate,pitch},i)=>{
    const x=t*scale,w=d*scale,col=!i?'#9caaba':locked.has(i)?gold:teal
    if(i){
     const b=numbers.children[i-1]
     b.setAttribute('aria-pressed',locked.has(i))
     b.title=`${vol.toFixed(1)} dB · Pan ${Math.round(pan*100)}% · ${pitch.toFixed(1)} st · ${rate.toFixed(2)}×`
    }
    const y=82+pan*26
    rect(x,y-22,w,44,col+'24')
    for(let k=0;k<w;k++){
     const h=(9+vol*.28)*(1+Math.abs(Math.cos(k*1.7)))*Math.exp(-2.5*k/w)
     rect(x+k,y-h,1,2*h,col)
    }
    if(w>=15)text(i?String(i):w>26?'원본':'A',x+w/2,148,col,'center')
   })
   info.textContent=`원본 1개 + 후보 ${v.count}개  ·  잠금 ${locked.size}개  ·  ${span.toFixed(1)}초`
  }
  sound=ac=>{
   const b=buffer(ac,span,2),left=b.getChannelData(0),right=b.getChannelData(1)
   for(const a of events){
    const freq=294*a.rate*2**(a.pitch/12),amp=.26*10**(a.vol/20)
    const pan=(a.pan+1)*Math.PI/4
    for(let k=0;k<a.d*sr;k++){
     const i=Math.floor(a.t*sr)+k,s=Math.tanh(amp*strike(k/sr,a.d,freq))
     left[i]=s*Math.cos(pan);right[i]=s*Math.sin(pan)
    }
   }
   return sourceFrom(ac,b)
  }
 }
 if(type==='loop'){
  slider('src','원본 길이',1,30,.1,8,'초')
  slider('len','Length',1,30,.1,5,'초')
  slider('fade','Crossfade',.1,5,.1,1,'초')
  const seam=slider('seam','Source Start',0,30,.001,3,'초')
  choice('shape','Curve Shape',['Linear','Inverted quadratic','Quadratic','Inverted quartic','Quartic','Cosine S-curve','Quartic S-curve'],1)
  let n,step,fade,half
  // Compare one long tile with repeated shorter tiles, keeping the longest feasible fade.
  function plan(){
   const requested=Math.min(v.fade,v.src*.45,v.len*.45)
   n=1;fade=Math.max(0,Math.min(requested,v.src-v.len))
   if(fade<requested-1e-6){
    for(let k=2;k<=Math.ceil(v.len/(requested/.9))+4;k++){
     const len=v.len/k,f=Math.min(requested,len*.9,v.src-len)
     if(f>fade+1e-6){n=k;fade=f}
    }
   }
   step=v.len/n;half=(step+fade)/2
   seam.min=half;seam.max=Math.max(half,v.src-half)
   seam.value=clamp(v.seam,half,v.src-half);seam.sync()
   seam.disabled=+seam.max-+seam.min<.001
   seam.parentNode.querySelector('output').textContent=v.seam.toFixed(2)+'초'
  }
  function curve(t){
   t=clamp(t)
   switch(v.shape){
    case 1:return 1-(1-t)**2
    case 2:return t*t
    case 3:return 1-(1-t)**4
    case 4:return t**4
    case 5:return Math.sin(t*Math.PI/2)
    case 6:return t<.5?8*t**4:1-8*(1-t)**4
    default:return t
   }
  }
  function envelope(t){return curve(Math.min(t,2*half-t)/fade)}
  render=()=>{
   plan();grid()
   const a=width/v.src,z=width/v.len
   text(`원본  ${v.src}초`,10,19)
   text('사용 구간',width-10,19,teal,'right')
   rect(0,29,width,25,'#303d49');rect((v.seam-half)*a,29,2*half*a,25,'#145978')
   rect(v.seam*a-1,25,2,33,gold)
   text(`루프  ${v.len}초`,10,78)
   text('겹치는 부분',width-10,78,gold,'right')
   for(let i=0;i<=n;i++){
    const x=(i*step-half)*z,w=2*half*z,y=88+i%2*34
    rect(x,y,w,30,colors[i%2]+'55')
    if(i){rect(x,86,fade*z,69,gold+'29');rect(x,85,fade*z,2,gold)}
    ctx.beginPath()
    for(let j=0;j<=128;j++)ctx.lineTo(x+j*w/128,y+28-26*envelope(j*2*half/128))
    ctx.strokeStyle='#e0f4fc';ctx.stroke()
   }
   info.textContent=`${n+1}개 조각  ·  실제 겹침 ${+fade.toFixed(3)}초  ·  반복 재생`+(seam.disabled?' · 원본 전체 사용 중':'')
  }
  sound=ac=>{
   const b=buffer(ac,v.len),data=b.getChannelData(0)
   function pad(t){
    return .14*Math.sin(tau*(110*t+.44*t*t))+.095*Math.sin(tau*164.81*t+Math.sin(2*t))+.09*Math.sin(tau*246.94*t)*(.6+.4*Math.sin(3.5*t))
   }
   for(let i=0;i<data.length;i++){
    const t=i/sr%step
    for(const u of [t+half,t-step+half]){
     if(u>=0&&u<=2*half)data[i]+=envelope(u)*pad(v.seam+u-half)
    }
   }
   return sourceFrom(ac,b,true)
  }
 }
 if(type==='seq'){
  slider('len','Length',1,10,.1,5,'초')
  choice('mode','간격 단위',['Sec','Grid · 120 BPM','RPM'])
  const space=slider('gap','Interval',.05,2,.05,.25)
  slider('poly','Polyphony',1,8,1,1)
  slider('release','Release',0,3,.05,0,'초')
  slider('pitch','Pitch Var.',0,3,.1,0,' st')
  choice('random','Rand mode',['Repeat Cycle','True Random'])
  check('no','No Same Consec.')
  let seed=1,events=[],span
  button(q('.labTransport'),'Shuffle',()=>{seed+=83;update()})
  render=key=>{
   if(key==='mode'){
    const [min,max,step,value]=[[.05,2,.05,.25],[1,10,1,4],[60,1200,1,300]][v.mode]
    Object.assign(space,{min,max,step,value});space.sync()
   }
   space.parentNode.querySelector('output').textContent=v.gap+['초','분음표',' RPM'][v.mode]
   const gap=[v.gap,2/v.gap,60/v.gap][v.mode],r=random(seed*83492791)
   const bag=()=>{
    const a=[0,1,2]
    for(let i=2;i>0;i--){const j=Math.floor(r()*(i+1));[a[i],a[j]]=[a[j],a[i]]}
    return a
   }
   const order=[],cycle=bag(),busy=Array(v.poly+(v.release?4:0)).fill(0),last=[]
   events=[]
   for(let i=0;i<Math.ceil(v.len/gap-1e-8);i++){
    if(i%3===0){
     const b=v.random?bag():cycle
     if(v.no&&order.at(-1)===b[0])[b[0],b[1]]=[b[1],b[0]]
     order.push(...b)
    }
    const t=i*gap,kind=order[i],rate=2**((2*r()-1)*v.pitch/12),d=[.42,.65,.8][kind]/rate
    let row=busy.findIndex(end=>end<=t)
    if(row<0)row=busy.indexOf(Math.min(...busy.slice(0,v.poly)))
    const prev=last[row]
    if(prev&&prev.t+prev.d>t)prev.d=t-prev.t
    last[row]={kind,t,d,row,rate};events.push(last[row]);busy[row]=t+d+v.release
   }
   span=Math.max(v.len,...events.map(a=>a.t+a.d))
   grid();text('A  낮은 북',10,18,teal);text('B  나무',width*.39,18,blue);text('C  금속',width-10,18,colors[2],'right')
   const rows=Math.max(v.poly,last.length),scale=width/span,h=128/rows
   const samples=new Map()
   for(let row=0;row<rows;row++)rect(0,Math.round(28+h*(row+.5)),width,1,'#344452')
   events.forEach(a=>{
    const n=Math.ceil(a.d*sr),key=[a.kind,a.rate,n].join('/')
    if(!samples.has(key)){
     const wave=new Float32Array(n),freq=[124,330,590][a.kind]*a.rate
     for(let i=0;i<n;i++)wave[i]=.21*strike(i/sr,a.d,freq,a.kind===2?1:0)
     samples.set(key,wave)
    }
    a.wave=samples.get(key)
    const x=Math.round(a.t*scale),w=Math.max(1,Math.round((a.t+a.d)*scale)-x)
    const y=28+h*(a.row+.5),color=colors[a.kind],amp=(h-3)/.62
    // Draw the full sample range per screen pixel so short transients stay visible.
    for(let j=0,i=0;j<w;j++){
     let low=0,high=0
     const end=Math.floor((j+1)*n/w)
     for(;i<end;i++){low=Math.min(low,a.wave[i]);high=Math.max(high,a.wave[i])}
     rect(x+j,y-high*amp,1,Math.max(1,(high-low)*amp),color)
    }
    if(w>=15&&h>=56)text('ABC'[a.kind],x+w/2,y-h/2+13,color,'center')
   })
   rect(width*v.len/span-1,24,1,132,gold)
   info.textContent=`${events.length}번 재생  ·  ${+gap.toFixed(3)}초 간격  ·  ${last.length}줄 사용`
  }
  sound=ac=>{
   const b=buffer(ac,span),data=b.getChannelData(0)
   for(const {t,wave} of events){
    const start=Math.floor(t*sr)
    for(let i=0;i<wave.length;i++)data[start+i]+=wave[i]
   }
   return sourceFrom(ac,b)
  }
 }
 if(type==='xy'){
  slider('glide','Glide Speed',.01,1,.01,.25)
  slider('radius','Radius',0,.3,.01,0)
  slider('speed','Speed',-1,1,.01,0)
  slider('shape','Shape',0,1,.01,0)
  const modes=['Normal','Center Peak','Radial Peak','Radial Valley']
  choice('xmode','X · 좌우 위치',modes)
  choice('ymode','Y · 밝기',modes)
  let x=.5,y=.5,tx=x,ty=y,a=0,b=0,last=0,X=x,Y=y
  button(q('.labTransport'),'가운데로',()=>{tx=ty=.5;run()})
  canvas.tabIndex=0
  canvas.className='labPad'
  canvas.setAttribute('aria-label','가로로 끌면 좌우 위치, 세로로 끌면 밝기 조절. 방향키도 사용할 수 있습니다.')
  function target(e){
   const box=canvas.getBoundingClientRect()
   tx=clamp((e.clientX-box.left)/box.width);ty=clamp(1-(e.clientY-box.top)/box.height);run()
  }
  canvas.onpointerdown=e=>{if(!e.button){canvas.setPointerCapture(e.pointerId);target(e)}}
  canvas.onpointermove=e=>{if(canvas.hasPointerCapture(e.pointerId))target(e)}
  canvas.onkeydown=e=>{
   const d={ArrowLeft:[-.05,0],ArrowRight:[.05,0],ArrowUp:[0,.05],ArrowDown:[0,-.05]}[e.key]
   if(d){e.preventDefault();tx=clamp(tx+d[0]);ty=clamp(ty+d[1]);run()}
  }
  animated=t=>{
   const dt=last?clamp((t-last)*.03,0,3):1
   last=t
   const g=1-(1-v.glide)**dt
   x+=(tx-x)*g;y+=(ty-y)*g;a+=v.speed*1.2*dt;b+=v.speed*.52*dt
   const dx=Math.cos(a)*v.radius,dy=Math.sin(a)*v.radius*(1-v.shape)
   const fx=clamp(x+dx*Math.cos(b)-dy*Math.sin(b)),fy=clamp(y+dx*Math.sin(b)+dy*Math.cos(b))
   const dist=clamp(Math.hypot(fx-.5,fy-.5)*2)
   const response=(mode,val)=>[val,1-Math.abs(val-.5)*2,1-dist,dist][mode]
   X=response(v.xmode,fx);Y=response(v.ymode,fy)
   grid()
   for(let i=1;i<8;i++)rect(0,i*height/8,width,1,'#202b34')
   line(width/2,0,width/2,height,'#476179');line(0,height/2,width,height/2,'#476179')
   text('밝게',10,20);text('어둡게',10,height-10);text('L',10,height/2-8);text('R',width-10,height/2-8,muted,'right')
   dot(tx*width,(1-ty)*height,5,gold)
   dot(fx*width,(1-fy)*height,19,teal+'29');dot(fx*width,(1-fy)*height,8,teal)
   const label=`X  ${Math.round(X*100)}%   ·   Y  ${Math.round(Y*100)}%`
   if(info.textContent!==label)info.textContent=label
   if(playing){
    const {ac,filter,output}=playing
    output.pan.setTargetAtTime(2*X-1,ac.currentTime,.025)
    filter.frequency.setTargetAtTime(190*23**Y,ac.currentTime,.025)
   }
   return v.radius*v.speed!==0||Math.hypot(tx-x,ty-y)>.0001
  }
  render=()=>run()
  sound=ac=>{
   const source=ac.createOscillator(),filter=ac.createBiquadFilter(),output=ac.createStereoPanner(),level=ac.createGain()
   level.gain.value=.23;source.type='sawtooth';source.frequency.value=146.83
   filter.frequency.value=190*23**Y;output.pan.value=2*X-1
   source.connect(filter);filter.connect(level);level.connect(output)
   return {source,filter,output}
  }
 }
 if(type==='dyn'){
  slider('threshold','Threshold',.001,.3,.001,.01)
  slider('silence','Min Length',.001,2,.001,.2,'초')
  check('peaks','Peak Marker',true)
  check('trim','나눈 조각만 듣기',true)
  const hits=[[.06,.58,.7],[.73,.44,.64],[1.53,.38,.11],[2.27,.82,.72],[3.52,.27,.48],[4.05,.59,.61]]
  const envelope=Array.from({length:5000},(_,i)=>{
   let amp=0
   for(const [t,d,g] of hits){
    const k=i/1000-t
    if(k>=0&&k<d)amp=Math.max(amp,g*Math.min(1,k*45)*(1-k/d)**2)
   }
   return amp
  })
  let regions
  render=()=>{
   grid(10)
   regions=[]
   let start=0
   for(let i=0;i<envelope.length;){
    if(envelope[i]>v.threshold){i++;continue}
    const at=i
    while(i<envelope.length&&envelope[i]<=v.threshold)i++
    if(i-at>=Math.round(v.silence*1000)){
     if(start<at)regions.push([start,at])
     start=i
    }
   }
   if(start<5000)regions.push([start,5000])
   const scale=width/5000
   text('원본  5초',10,19);text('남는 구간',width-10,19,teal,'right')
   regions.forEach(([a,b],i)=>{
    rect(a*scale,28,(b-a)*scale,101,'#193940')
    rect(a*scale,135,(b-a)*scale,21,teal)
    if((b-a)*scale>14)text(String(i+1),(b+a)/2*scale,150,ink,'center')
   })
   for(let i=0;i<5000;i++){
    const h=envelope[i]*(44+23*Math.cos(i*2.71))
    rect(i*scale,78-h,1,h*2,teal)
   }
   for(const sign of [-1,1])rect(0,78+sign*v.threshold*67,width,1,'#ff967c')
   if(v.peaks)for(const [a,b] of regions){
    let m=a
    for(let i=a;i<b;i++)if(envelope[i]>envelope[m])m=i
    rect(m*scale,26,2,104,gold)
   }
   info.textContent=`${regions.length}개 조각  ·  남는 길이 ${(regions.reduce((s,[a,b])=>s+b-a,0)/1000).toFixed(2)}초`
  }
  sound=ac=>{
   const b=buffer(ac,5),data=b.getChannelData(0)
   for(const [a,end] of v.trim?regions:[[0,5000]]){
    for(let k=a*16;k<end*16;k++){
     const t=k/sr
     data[k]=.65*envelope[k>>4]*Math.sin(tau*210*t)*Math.min(1,(k-a*16)/48,(end*16-k)/48)
    }
   }
   return sourceFrom(ac,b)
  }
 }
 const observer=new ResizeObserver(resize)
 observer.observe(canvas.parentElement)
 resize()
 function pause(){paused=true;cancelAnimationFrame(raf);raf=0;stop()}
 return {pause,resume(){paused=false;resize();run()},destroy(){dead=true;pause();observer.disconnect()}}
}
document.addEventListener('visibilitychange',()=>document.hidden?labSession?.stop():labSession?.resume())
window.addEventListener('pagehide',()=>labSession?.stop())
window.addEventListener('pageshow',()=>labSession?.resume())

