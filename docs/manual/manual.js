
'use strict'
const $=s=>document.querySelector(s)
const paths={
menu:'M3 5h18M3 12h18M3 19h18',find:'M17 10a7 7 0 1 0-14 0 7 7 0 0 0 14 0M15 15l6 6',
close:'M5 5l14 14M19 5L5 19',sun:'M17 12a5 5 0 1 0-10 0 5 5 0 1 0 10 0M12 1v2m0 18v2M1 12h2m18 0h2M4 4l1.5 1.5m13 13L20 20M4 20l1.5-1.5m13-13L20 4',moon:'M20.5 14A9 9 0 0 1 10 3.5 9 9 0 1 0 20.5 14Z',
next:'M4 12h16m-6-6 6 6-6 6',back:'M20 12H4m6-6-6 6 6 6',down:'m6 9 6 6 6-6',
book:'M12 6Q7 3 2 5v14q5-2 10 1 5-3 10-1V5q-5-2-10 1v14',
edit:'M3 6h5m4 0h9M3 12h12m4 0h2M3 18h3m4 0h11M8 4h4v4H8zM15 10h4v4h-4zM6 16h4v4H6z',
audio:'M2 10v4m4-9v14M10 2v20m4-15v10m4-12v14m4-9v4',
meter:'M3 19V9h4v10zM10 19V4h4v15zM17 19v-7h4v7z',
help:'M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0M9 9a3 3 0 1 1 4 3q-1 .5-1 2m0 3v.1',
expand:'M3 9V3h6m6 0h6v6m0 6v6h-6m-6 0H3v-6',
install:'M12 2v13m-5-5 5 5 5-5M4 16v5h16v-5',
keys:'M2 5h20v14H2zM6 9h.1m4 0h.1m4 0h.1m4 0h.1M7 15h10'
}
const icon=k=>`<svg viewBox="0 0 24 24" aria-hidden="true"><path d="${paths[k]}"/></svg>`
document.querySelectorAll('[data-icon]').forEach(el=>el.innerHTML=icon(el.dataset.icon))
function theme(){
 const light=document.documentElement.dataset.theme==='light'
 $('#theme').innerHTML=icon(light?'moon':'sun')
 $('#theme').title=light?'다크 모드':'라이트 모드'
 $('#theme').setAttribute('aria-label',$('#theme').title)
}
theme()
$('#theme').onclick=()=>{
 document.documentElement.dataset.theme=document.documentElement.dataset.theme==='light'?'dark':'light'
 try{localStorage.jkkManual=document.documentElement.dataset.theme}catch{}
 theme()
}
const groups=['시작하기','탐색 · 검색','편집 · 정리','사운드 디자인','모니터링 · 출력','유틸리티 · 문제 해결']
const pages=[],sections=[],media={"10":"10_xypad.png","12":"12_trackmanager.png","13":"13_renamer.png","14":"14_renderer.png","15":"15_visualizer_fluid.png","16":"16_themes.png","01":"01_hero_workspace.png","02":"02_mediabrowser_main.png","03":"03_mediabrowser_galaxy.png","04":"04_reatools_hub.png","06":"06_home.png","05":"05_search.png","07":"07_variator.png","08":"08_loopmaker.png","09":"09_capture.png"}
const sizes={'01':[1920,1600],'02':[1920,1080],'03':[1920,1080],'04':[1920,306],'05':[1202,660],'06':[1481,724],'07':[887,404],'08':[663,616],'09':[1687,367],10:[673,902],12:[1155,700],13:[1077,779],14:[1155,969],15:[1268,306],16:[1920,1080]}
const tidy=s=>plainText(s).toLowerCase().replace(/[\s_]+/g,'')
function indexGuide(){
pages.length=sections.length=0
let page,group=-1,section
for(const line of guide){
 const [id,label,title,desc]=line.slice(1).split('|')
 if(line.startsWith('@')){
  if(['intro','browser','hub','capture','visual','settings'].includes(id))group++
  page={id,label,title,desc,group,lines:[],heads:[]}
  pages.push(page)
  section={id,title:title||label,lines:[desc],page}
  sections.push(section)
 }else{
  page.lines.push(line)
  if(line.startsWith('#')){
   const [headingId,heading]=line.replace(/^#+/,'').split('|')
   section={id:headingId,title:heading,sub:line.startsWith('##'),lines:[],page}
   sections.push(section)
   page.heads.push(section)
  }else if(!line.startsWith('%')){
   const visible=line.replace(/^[1:;^|!?*%>=]/,'').replaceAll('|','  ')
   section.lines.push(visible)
  }
 }
}
}
indexGuide()
const introIds=['intro','install','faq']
const branches={
 browser:['browser','preview','galaxy','metadata','project','project-3'],
 hub:['hub','split']
}
function setParents(){
 for(const [root,ids] of Object.entries(branches)){
  const parent=pages.find(p=>p.id===root)
  for(const p of pages){
   if(!ids.includes(p.id))continue
   p.parent=parent.label
   if(p!==parent&&p.title)p.label=p.title
  }
 }
}
setParents()
const toolIcons={browser:'MediaBrowser',preview:'MediaBrowser',galaxy:'MediaBrowser',metadata:'MediaBrowser',project:'MediaBrowser',search:'Search',home:'Home',hub:'ReaTools',split:'ReaTools',tracks:'TrackManager',folder:'Folderitem',rename:'Renamer',capture:'GlobalSampler',variator:'Variator',loop:'Loopmaker',xy:'XYPad',visual:'Visualizer',render:'Renderer',video:'Renderer',settings:'Setting',startup:'Startup',theme:'Theme',actions:'Actions',profiler:'Profiler'}
function mark(id){
 const name=toolIcons[id.split('-')[0]]
 return name?`<span class="toolMark tool-${name}" aria-hidden="true"></span>`:''
}
function navigation(){
 const row=(id,label)=>`<a href="#${id}">${mark(id)}${label}</a>`
 const intro=introIds.map(id=>row(id,pages.find(p=>p.id===id).label)).join('')
 const tools=pages.filter(p=>!introIds.includes(p.id)&&(!p.parent||branches[p.id])).map(p=>{
  if(!branches[p.id])return row(p.id,p.label)
  const topics=branches[p.id].map(id=>{
   const target=sections.find(s=>s.id===id)
   if(!target)return ''
   const label=id==='browser'?'개요':target.title
   return `<a href="#${id}">${label}</a>`
  }).join('')
  return `<details><summary>${mark(p.id)}${p.label}${icon('down')}</summary><div class="topics">${topics}</div></details>`
 }).join('')
 return `<div class="introLinks">${intro}</div>${tools}`
}
const nav=$('#nav'),main=$('main'),toc=$('#toc')
nav.innerHTML=navigation()
function indexLabs(){
for(const [pageID,examples] of Object.entries(labs)){
 const owner=pages.find(p=>p.id===pageID)
 for(const [lab,name,title,hint] of examples){
  sections.push({id:'try-'+lab,page:owner,lab,title:'직접 해보기 · '+name,lines:[title,hint]})
 }
}
}
indexLabs()
const link=s=>s.replace(/\[([^\]]+)\]\(([\w-]+)\)/g,(_,label,id)=>id!=='mail'&&!sections.some(s=>s.id===id)?label:`<a href="${id==='mail'?'mailto:'+label:'#'+id}">${mark(id)}${label}</a>`)
const keys=s=>{
 const parts=s.split(' / '),shortcut=parts.pop()
 const context=parts.length?'<small class="keyTarget">'+parts.join(' / ')+'</small>':''
 return context+shortcut.split(/\+(?=\S)/).map(k=>'<kbd>'+k+'</kbd>').join('+')
}
function pageIntro(p,version=false){
 return (p.title?`<h1>${mark(p.id)}${p.title}${version?' <em>v2.0</em>':''}</h1>`:'')+(p.desc?`<p class="lead">${p.desc}</p>`:'')
}
function body(p){
 let i=0,h=0,out=''
 while(i<p.lines.length){
  const line=p.lines[i++],type=line[0],s=line.slice(1),[a,b,c]=s.split('|')
  if(type==='#'){
   const item=p.heads[h++],tag=item.sub?'h3':'h2'
   out+=`<${tag} id="${item.id}"><a href="#${item.id}">${item.title}</a></${tag}>`
  }else if(['1','|',';',':','^','*'].includes(type)){
   const rows=[s]
   const dataType=type==='|'?';':type==='^'?':':type
   while(p.lines[i]?.startsWith(dataType))rows.push(p.lines[i++].slice(1))
   if(type==='1')out+='<ol>'+rows.map(r=>`<li>${link(r)}</li>`).join('')+'</ol>'
   else if(type==='*')out+='<div class="cards">'+rows.map(r=>{
    const [to,name,info]=r.split('|')
    return `<a href="#${to}">${mark(to)||icon(to)}<strong>${name}</strong><small>${info}</small>${icon('next')}</a>`
   }).join('')+'</div>'
   else{
    const hasHeader=type==='|'||type==='^'
    out+='<table>'+rows.map((r,j)=>{
     const [term,meaning]=r.split('|'),t=hasHeader&&!j?'th':'td'
     return `<tr><${t}>${dataType===':'&&t==='td'?keys(term):term}</${t}><${t}>${link(meaning)}</${t}></tr>`
    }).join('')+'</table>'
   }
  }else if(type==='%')out+=`<figure><button class="picture" aria-label="${b} 확대"><img width="${sizes[a][0]}" height="${sizes[a][1]}" src="media/${media[a]}" alt="${b}">${icon('expand')}</button></figure>`
  else if(type==='?')out+=`<details><summary>${icon('down')}${a}</summary><p>${link(b)}</p></details>`
  else if(type==='>'||type==='!')out+=`<div class="note ${type==='!'?'warn':''}"><strong>${type==='!'?'주의':'팁'}</strong>${link(s)}</div>`
  else if(type==='=')out+=`<pre>${s.trim()}</pre>`
  else out+=`<p>${link(line)}</p>`
 }
 return out
}
function drawer(open){
 document.body.classList.toggle('drawer',open)
 $('#menu').setAttribute('aria-expanded',String(open))
}
$('#menu').onclick=()=>drawer(!document.body.classList.contains('drawer'))
$('#shade').onclick=()=>drawer(false)
let current,heads=[],revealTerms=[]
function spy(){
 const i=window.innerHeight+scrollY>=document.documentElement.scrollHeight-2?heads.length-1:Math.max(0,heads.filter(el=>el.getBoundingClientRect().top<125).length-1)
 Array.from(toc.children).forEach((el,j)=>el.classList.toggle('active',i===j))
 if(current?.parent){
  const sectionLink=heads.slice(0,i+1).reverse().map(h=>nav.querySelector(`[href="#${h.id}"]`)).find(Boolean)
  const target=sectionLink||nav.querySelector(`[href="#${current.id}"]`)
  if(!target.hasAttribute('aria-current')){
   nav.querySelector('[aria-current]')?.removeAttribute('aria-current')
   target.setAttribute('aria-current','page')
  }
 }
}
function render(){
 drawer(false)
 const id=location.hash.slice(1),route=sections.find(s=>s.id===id),p=route?.page||pages[0]
 if(p!==current){
  labSession?.destroy()
  labSession=null
  current=p
  const n=pages.indexOf(p)
  document.title=(n?plainText(p.title||p.label)+' · ':'')+'JKK ReaTools v2.0 매뉴얼'
  const active=nav.querySelector(`[href="#${p.id}"]`)
  nav.querySelector('[aria-current]')?.removeAttribute('aria-current')
  active.setAttribute('aria-current','page')
  const branch=active.closest('details')
  if(branch)branch.open=true
  if(active.offsetTop<nav.scrollTop||active.offsetTop>nav.scrollTop+nav.clientHeight-60)nav.scrollTop=active.offsetTop-nav.clientHeight/2
  const foot=(other,prev)=>other?`<a href="#${other.id}">${icon(prev?'back':'next')}<span><small>${prev?'이전':'다음'} 문서</small>${mark(other.id)}${other.label}</span></a>`:'<span></span>'
  const crumb=introIds.includes(p.id)?'시작하기':p.parent||groups[p.group]
  main.innerHTML=`<div class="crumb">${crumb}${crumb===p.label?'':' <span>/</span> '+p.label}</div>${pageIntro(p,!n)}${body(p)}<footer>${foot(pages[n-1],true)}${foot(pages[n+1],false)}</footer>`
  mountEditButton(p)
  attachLab(p)
  if(p.id==='intro'){
   const tryLinks=sections.filter(s=>s.lab).map(s=>`<a href="#${s.id}">${mark(s.page.id)}${s.title.split(' · ')[1]}</a>`).join('')
   ;(main.querySelector('figure')||main.querySelector('.crumb')).insertAdjacentHTML('afterend',`<section class="labLinks"><strong>직접 해보기</strong><p>설정을 바꾸고 예시 소리를 들어 보세요. REAPER 없이도 연습할 수 있습니다.</p><div>${tryLinks}</div></section>`)
  }
  $('aside b').hidden=!p.heads.length
  $('aside b').innerHTML=mark(p.id)+'이 페이지에서'
  toc.innerHTML=p.heads.map(t=>`<a class="${t.sub?'sub':''}" href="#${t.id}">${t.title}</a>`).join('')
  heads=[...main.querySelectorAll('h2,h3')]
 }
 const dest=route?.lab?labSession.select(route.lab):heads.find(el=>el.id===id)
 if(revealTerms.length){
  for(const detail of main.querySelectorAll('details')){
   if(revealTerms.some(word=>tidy(detail.textContent).includes(word)))detail.open=true
  }
  revealTerms=[]
 }
 if(dest)dest.scrollIntoView()
 else scrollTo(0,0)
 main.focus({preventScroll:true})
 spy()
}
history.scrollRestoration='manual'
window.addEventListener('hashchange',render)
window.addEventListener('scroll',spy,{passive:true})
window.addEventListener('resize',spy)
document.addEventListener('click',e=>{
 const a=e.target.closest('a[href^="#"]')
 if(a){

  if($('#search').open){
   revealTerms=term.value.trim().toLowerCase().split(/\s+/).filter(Boolean)
   $('#search').close()
  }
  if(a.hash===location.hash){e.preventDefault();render()}
 }
})
const search=$('#search'),term=$('#term'),results=$('#results'),photo=$('#photo')
let cursor=0
function choose(n){
 const count=results.querySelectorAll('a').length
 if(!count)return
 cursor=(n+count)%count
 Array.from(results.children).forEach((el,i)=>el.classList.toggle('selected',i===cursor))
 results.children[cursor].scrollIntoView({block:'nearest'})
}
function query(){
 const words=term.value.trim().toLowerCase().split(/\s+/).map(tidy)
 results.replaceChildren()
 const hits=[]
 for(const s of sections){
  if(!words[0]&&s.id!==s.page.id)continue
  const title=tidy(s.title+' '+s.page.label+' '+s.page.title+' '+(s.page.parent||'')),lines=s.lines.map(tidy)
  if(!words.every(w=>title.includes(w)||lines.some(l=>l.includes(w))))continue
  const match=lines.findIndex(l=>words.some(w=>l.includes(w)))
  hits.push({s,line:s.lines[Math.max(0,match)],score:words.filter(w=>title.includes(w)).length*2+Number(s.id===s.page.id)})
 }
 for(const {s,line} of hits.sort((a,b)=>b.score-a.score)){
  const a=document.createElement('a'),title=document.createElement('strong'),snippet=document.createElement('small')
  a.href='#'+s.id
  title.textContent=plainText((s.id===s.page.id?'':s.page.label+'  /  ')+s.title)
  title.insertAdjacentHTML('afterbegin',mark(s.page.id))
  snippet.textContent=plainText(line||s.page.desc)
  a.append(title,snippet)
  results.append(a)
 }
 if(!hits.length)results.textContent='검색 결과가 없습니다. 다른 단어나 짧은 구문을 입력해 보세요.'
 choose(0)
}
function openSearch(){
 drawer(false)
 if(!search.open)search.showModal()
 term.value=''
 term.focus()
 query()
}
$('#find').onclick=openSearch
term.oninput=query
document.addEventListener('keydown',e=>{
 if(e.isComposing||photo.open||document.querySelector("#writer[open]"))return
 if((e.ctrlKey||e.metaKey)&&e.key.toLowerCase()==='k'||e.key==='/'&&!search.open){
  e.preventDefault();openSearch()
 }else if(search.open&&['ArrowDown','ArrowUp','Enter'].includes(e.key)&&e.target===term){
  e.preventDefault()
  if(e.key==='Enter')results.querySelector('.selected')?.click()
  else choose(cursor+(e.key==='ArrowDown'?1:-1))
 }else if(e.key==='Escape')drawer(false)
})
function zoom(big){
 photo.classList.toggle('big',big)
 $('#zoom').textContent=big?'화면에 맞춤':'원본 크기'
}
main.onclick=e=>{
 const img=e.target.closest('.picture')?.querySelector('img')
 if(!img)return
 $('#photo img').src=img.src
 $('#photo img').alt=img.alt
 zoom(false)
 photo.showModal()
}
$('#zoom').onclick=$('#photo img').onclick=()=>zoom(!photo.classList.contains('big'))
for(const dialog of [photo,search])dialog.onclick=e=>{
 if(e.target===dialog||e.target.closest('[data-close]'))dialog.close()
}
render()

