const originalLayout=document.documentElement.cloneNode(true)
originalLayout.querySelector('main').replaceChildren()
const revisions=[]
let unsaved=false
function mountEditButton(p){
 const bar=document.createElement('span')
 bar.className='editActions'
 const edit=document.createElement('button')
 edit.innerHTML=icon('edit')+'문서 편집'
 edit.onclick=()=>editPage(p)
 if(unsaved){
  const save=document.createElement('button')
  save.textContent='HTML 저장'
  save.onclick=downloadManual
  bar.append(save)
 }
 bar.append(edit)
 main.querySelector('.crumb').prepend(bar)
}
function downloadManual(){
 const doc=originalLayout.cloneNode(true)
 doc.removeAttribute('data-theme')
 doc.querySelector('#guideData').textContent='\nconst guide = '+JSON.stringify(guide).replaceAll('<','\\u003c')+';\n'
 doc.querySelector('main').innerHTML='<div id="contents"><h1>JKK ReaTools v2.0</h1>'+navigation()+'</div>'+pages.map(p=>`<article id="${p.id}">${pageIntro(p)}${body(p)}<a href="#contents">목차로 돌아가기 ↑</a></article>`).join('\n').replaceAll('<details>','<details open>')
 for(const img of doc.querySelectorAll('article img')){
  img.dataset.id=Object.keys(media).find(id=>media[id]===img.src)
 }
 const blob=new Blob(['<!doctype html>\n',doc.outerHTML],{type:'text/html;charset=utf-8'})
 const a=document.createElement('a')
 a.href=URL.createObjectURL(blob);a.download='JKK_ReaTools_Manual.html'
 document.body.append(a);a.click();a.remove()
 setTimeout(()=>URL.revokeObjectURL(a.href),60000)
 unsaved=false
 main.querySelector('.editActions')?.remove()
 mountEditButton(current)
}
function refreshGuide(next){
 const position=scrollY,previous=current.id
 guide.splice(0,guide.length,...next)
 indexGuide();setParents();indexLabs()
 if(location.hash&&!sections.some(s=>s.id===location.hash.slice(1)))history.replaceState(null,'','#'+previous)
 nav.innerHTML=navigation()
 unsaved=true;current=null
 render();scrollTo(0,position)
}
const plainText=s=>s.replace(/&#(\d+);/g,(_,n)=>String.fromCodePoint(+n)).replaceAll('&lt;','<').replaceAll('&gt;','>').replaceAll('&quot;','"').replaceAll('&amp;','&')
function editPage(p){
 labSession?.stop()
 const start=guide.findIndex(l=>l.startsWith('@'+p.id+'|'))
 const dlg=document.createElement('dialog')
 dlg.id='writer';dlg.setAttribute('aria-label','문서 편집')
 dlg.innerHTML=`<div class="writeTop"><strong>문서 편집</strong><button class="cancel">닫기</button></div>
 <div class="writeJump"><select aria-label="편집할 부분으로 이동"></select><button class="undo">되돌리기</button></div>
 <div class="writeList"></div>
 <div class="writeEnd"><small>‘적용’은 이 창에서만 유지됩니다. 작업을 마치면 전체 매뉴얼을 새 HTML 파일로 저장하세요.</small>
 <div><button class="apply">적용</button><button class="download">HTML 저장</button></div></div>`
 document.body.append(dlg)
 const q=s=>dlg.querySelector(s),list=q('.writeList'),jump=q('select')
 let changed=false
 const nodes=new Map(),actions=[],edits=[]
 const titleLine=guide[start].split('|')
 const fields={'|':['첫 열 제목','둘째 열 제목'],'^':['단축키 열 제목','동작 열 제목'],';':['항목','설명'],'=':['저장소 주소'],'%':['이미지 설명'],':':['조작','동작'],'?':['질문','답변'],'*':['바로가기','설명'],'1':['단계'],'>':['팁'],'!':['주의'],'#':['제목'],'##':['소제목'],'':['본문'],'@':['문서 제목','소개']}
 function rebuildJump(){
  const last=actions[+jump.value]
  actions.length=0;jump.replaceChildren()
  for(const row of list.querySelectorAll('[data-kind="@"],[data-kind^="#"]')){
   const name=row.querySelector('textarea').value
   const opt=document.createElement('option')
   opt.textContent=(row.dataset.kind==='##'?'　':'')+(name||(row.dataset.kind==='@'?p.label:'새 제목'))
   opt.value=actions.length;actions.push(row);jump.append(opt)
   if(row===last)opt.selected=true
  }
 }
 function removeRows(rows){
  const before=Array.from(list.children)
  for(const r of rows)r.remove()
  edits.push(()=>{list.replaceChildren(...before);rows[0].scrollIntoView({block:'nearest'})})
 }
 function add(line,after){
  const kind=line.startsWith('##')?'##':Object.hasOwn(fields,line[0])?line[0]:''
  const header=kind==='|'||kind==='^',heading=kind.startsWith('#')
  const row=document.createElement('div')
  row.className='writeRow'
  row.dataset.kind=kind
  const values=line.slice(kind.length).split('|')
  let prefix=kind
  if(kind==='@'){prefix='@'+values.splice(0,2).join('|')+'|'}
  if(kind==='*'||kind==='%'||heading)prefix+=values.shift()+'|'
  const labels=fields[kind]
  const inputs=values.map((raw,i)=>{
   const label=document.createElement('label'),box=document.createElement('textarea')
   label.textContent=labels[i]
   const links=[]
   const initial=plainText(raw.replace(/\[([^\]]+)\]\(([\w-]+)\)/g,(_,name,id)=>{links.push([plainText(name),id]);return name}))
   box.value=initial;box.rows=1
   function fit(){box.style.height='auto';box.style.height=box.scrollHeight+4+'px'}
   box.oninput=()=>{changed=true;fit();if(heading||kind==='@')rebuildJump()}
   if(kind==='@'){
    const toggle=document.createElement('button')
    toggle.type='button';toggle.className='removeField'
    function sync(){
     toggle.textContent=labels[i]+(box.hidden?' 추가':' 삭제')
     label.classList.toggle('removed',box.hidden)
    }
    box.hidden=!initial;sync()
    toggle.onclick=e=>{
     e.preventDefault()
     const hidden=box.hidden,value=box.value
     box.hidden=!hidden
     if(box.hidden)box.value=''
     sync();changed=true
     if(!box.hidden){box.focus();fit()}
     edits.push(()=>{box.hidden=hidden;box.value=value;sync();if(!hidden)fit()})
     rebuildJump();updateUndo()
    }
    label.append(toggle)
   }
   label.append(box)
   if(links.length){
    const tip=document.createElement('small')
    tip.textContent='링크를 유지하려면 다음 문구를 그대로 두세요. '+links.map(x=>x[0]).join(' · ')
    label.append(tip)
   }
   row.append(label)
   return ()=>{
    if(box.value===initial&&initial)return raw
    const value=box.value.trim()
    if(!value&&kind==='@')return ''
    if(!value){box.focus();box.setCustomValidity('내용을 입력하거나 행을 삭제하세요.');box.reportValidity();box.setCustomValidity('');throw new Error('empty')}
    const escape=t=>t.replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;').replaceAll('"','&quot;').replaceAll('|','&#124;').replaceAll('[','&#91;').replaceAll('\n','&#10;')
    let result=escape(value)
    for(const [name,id] of links)result=result.replace(escape(name),()=>`[${escape(name)}](${id})`)
    if(!kind&&/^[1:;^#@*%?!=>|]/.test(result))result='&#'+result.charCodeAt(0)+';'+result.slice(1)
    return result
   }
  })
  nodes.set(row,()=>prefix+inputs.map(fn=>fn()).join('|'))
  if(after)after.after(row);else list.append(row)
  const tools=document.createElement('div');tools.className='writeTools'
  function cmd(name,fn){
   const b=document.createElement('button');b.textContent=name;b.onclick=()=>{changed=true;fn();rebuildJump();updateUndo()}
   tools.append(b)
  }
  function insert(k){
   let lines
   if(k==='table')lines=['|항목|설명',';|']
   else if(k==='shortcuts')lines=['^키 · 제스처|동작',':|']
   else if(k.startsWith('#'))lines=[k+p.id+'-new-'+Date.now().toString(36)+'|']
   else lines=[k+(fields[k].length===2?'|':'')]
   const items=[]
   for(const l of lines)items.push(add(l,items.at(-1)||row))
   edits.push(()=>items.forEach(item=>item.remove()))
   items.at(-1).querySelector('textarea').focus()
  }
  const data=kind==='|'?';':kind==='^'?':':kind
  if([';',':','1','?'].includes(data))cmd('+ 행',()=>insert(data))
  const picker=document.createElement('select')
  picker.setAttribute('aria-label','아래에 추가')
  for(const [k,name] of [['none','아래에 추가'],['#','제목'],['##','소제목'],['','문단'],['1','단계'],['table','표'],['shortcuts','단축키 표'],['>','팁'],['!','주의'],['?','질문과 답변']]){
   picker.add(new Option(name,k))
  }
  picker.onchange=()=>{
   const k=picker.value;picker.selectedIndex=0
   if(k==='none')return
   changed=true;insert(k);rebuildJump();updateUndo()
  }
  tools.append(picker)
  if(kind!=='@'){
   if(!heading&&!header){
    for(const [label,prev] of [['↑',true],['↓',false]])cmd(label,()=>{
     const neighbor=prev?row.previousElementSibling:row.nextElementSibling
     if(!neighbor||neighbor.dataset.kind!==kind)return
     if(prev)neighbor.before(row);else neighbor.after(row)
     edits.push(()=>prev?neighbor.after(row):neighbor.before(row))
    })
   }
   if(heading||header){
    cmd(heading?'구역 삭제':'표 전체 삭제',()=>{
     const rows=[row]
     for(let r=row.nextElementSibling;r;r=r.nextElementSibling){
      const t=r.dataset.kind
      if(header?t!==data:t==='#'||(kind==='##'&&t==='##'))break
      rows.push(r)
     }
     if(rows.length===1||confirm((heading?'이 제목부터 다음 같은 단계의 제목 전까지':'머리글과 표의 모든 행')+' 총 '+rows.length+'개 항목을 삭제할까요?'))removeRows(rows)
    })
   }
   cmd(heading?'제목만 삭제':header?'머리글만 삭제':'삭제',()=>removeRows([row]))
   if([';',':','1','?'].includes(kind)){
    const tick=document.createElement('input')
    tick.type='checkbox';tick.setAttribute('aria-label','여러 행 선택')
    tick.onchange=updateUndo
    tools.prepend(tick)
   }
  }
  row.append(tools)
  return row
 }
 add(guide[start])
 for(const line of p.lines)add(line)
 rebuildJump()
 const bulk=document.createElement('button')
 bulk.className='bulkDelete'
 q('.writeJump').append(bulk)
 bulk.onclick=()=>{
  const rows=Array.from(list.querySelectorAll('input:checked'),el=>el.closest('.writeRow'))
  if(rows.length&&confirm('선택한 '+rows.length+'개 행을 삭제할까요?')){
   changed=true;removeRows(rows);updateUndo()
  }
 }
 jump.onchange=()=>actions[+jump.value].scrollIntoView({block:'start'})
 function updateUndo(){
  const count=list.querySelectorAll('input:checked').length
  bulk.hidden=!count;bulk.textContent='선택 삭제 ('+count+')'
  q('.undo').disabled=!edits.length&&!revisions.length
  q('.undo').textContent=edits.length?'행 변경 취소':'이전 적용 취소'
 }
 q('.undo').onclick=()=>{
  if(edits.length){edits.pop()();rebuildJump();updateUndo();return}
  if(revisions.length&&confirm('마지막으로 적용한 '+revisions.at(-1).name+' 문서의 변경을 취소할까요? 지금 입력 중인 내용도 닫힙니다.')){
   dlg.close();refreshGuide(revisions.pop().data)
  }
 }
 function close(){
  if(!changed||confirm('이번에 입력한 내용을 적용하지 않고 닫을까요?'))dlg.close()
 }
 q('.cancel').onclick=close
 dlg.oncancel=e=>{e.preventDefault();close()}
 dlg.onclose=()=>{dlg.remove();labSession?.resume()}
 function commit(save){
  if(changed){
   let rows
   try{rows=Array.from(list.children,r=>nodes.get(r)())}catch(e){if(e.message==='empty')return;throw e}
   const next=guide.slice()
   
   next.splice(start,1+p.lines.length,...rows)
   revisions.push({name:plainText(titleLine[2]||p.label),data:guide.slice()})
   if(revisions.length>30)revisions.shift()
   refreshGuide(next)
  }
  dlg.close()
  if(save)downloadManual()
 }
 q('.apply').onclick=()=>commit(false)
 q('.download').onclick=()=>commit(true)
 updateUndo();dlg.showModal()
 const boxes=[...dlg.querySelectorAll('textarea')]
 const heights=boxes.map(b=>b.scrollHeight+4)
 boxes.forEach((b,i)=>b.style.height=heights[i]+'px')
 list.scrollTop=0
}
window.addEventListener('beforeunload',e=>{if(unsaved||document.querySelector('#writer[open]')){e.preventDefault();e.returnValue=''}})
