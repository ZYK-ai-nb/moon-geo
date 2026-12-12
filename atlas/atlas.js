// Only presentation, file handling and view transforms live here. The index,
// point decisions, assignment, preview and revisions are owned by MoonBit.
(() => {
'use strict';
const $ = id => document.getElementById(id);
const NS = 'http://www.w3.org/2000/svg';
const icons = {
  open:'M3 7h6l2-3h5l3 3h2v3H6L3 20Z M3 20h16l3-10',
  save:'M12 3v12m-5-5 5 5 5-5M4 16v5h16v-5',
  dots:'M7 6a2 2 0 1 1-4 0 2 2 0 1 1 4 0M21 9a2 2 0 1 1-4 0 2 2 0 1 1 4 0M13 18a2 2 0 1 1-4 0 2 2 0 1 1 4 0',
  undo:'M9 5 3 11l6 6 M3 11h11q7 0 7 8',
  pointer:'M4 3l16 8-7 2-3 7ZM14 14l6 6',
  polygon:'M5 5h4v4H5z M15 3h4v4h-4z M17 15h4v4h-4z M4 17h4v4H4z M9 7l6-2m2 2 2 8m-2 2L8 19M6 17 7 9',
  pencil:'M3 21l1-5L17 3l4 4L8 20zM14 6l4 4',
  trash:'M3 6h18M9 6V3h6v3M5 6l1 15h12l1-15M10 10v7m4-7v7',
  plus:'M4 12h16M12 4v16',minus:'M4 12h16',close:'M5 5l14 14M19 5 5 19',
  fit:'M4 9V4h5m6 0h5v5m0 6v5h-5M9 20H4v-5M9 12h6m-3-3v6',
  layers:'M2 7l10-5 10 5-10 5ZM2 12l10 5 10-5M2 17l10 5 10-5',
  shield:'M12 2 3 6v5q0 7 9 11 9-4 9-11V6ZM8 11l3 3 5-5'
};
function svg(tag, attrs, parent, label) {
  const el = document.createElementNS(NS,tag);
  for (const k in attrs) el.setAttribute(k,attrs[k]);
  if (label !== undefined) el.textContent=label;
  parent.append(el);
  return el;
}
for(const b of document.querySelectorAll('[data-icon]')) {
  const icon=svg('svg',{viewBox:'0 0 24 24',fill:'none',stroke:'currentColor','stroke-width':1.8,
    'stroke-linejoin':'round','stroke-linecap':'round','aria-hidden':'true'},b);
  svg('path',{d:icons[b.dataset.icon]},icon);
  b.prepend(icon);
}
const palette=['#93cdbb','#8dc9db','#d9c9a4','#f1bf94','#a7b8e4','#e8afb3','#accf92','#bfb2dd','#78c8c9'];
const scene=$('scene'), parse=JSON.parse, str=JSON.stringify;
const checkpoint={op:'checkpoint'};
const emptyPoints='{"type":"FeatureCollection","features":[]}';
const source=parse(DATA.regions);
const delivery=parse(DATA.delivery);
const labels=new Map(source.features.map(f=>[f.id,f.properties.name]));
const anchors=[[21.1,-29.5],[20.6,-33.17],[25.4,-26.4],[26.4,-28.35],[28.1,-25.93],[30.27,-26.24],[29.25,-23.64],[30.65,-28.25],[26.7,-32.3]];
let live, snap, joined, joinRaw, points, dataset, title, selected, cursor, undo, sourceNames=new Map();
let drawing, pending, noticeTimer, unassigned=0, scale=1, factor=1, mid=[0,0], drag;
let width=1,height=1, initial=1, previewIds=new Set(), sampleFile=false;
const numberOK=/^-?(0|[1-9]\d*)(\.\d+)?([eE][+-]?\d+)?$/;
const color=id=>palette[((id-1)%palette.length+palette.length)%palette.length];
function names(id) {
  if(dataset==='za' && labels.has(id)) return labels.get(id);
  if(dataset==='delivery') return ({7:'原配送区',11:'西配送区',12:'东配送区'})[id] || '区域 '+id;
  return sourceNames.get(id) || '区域 '+id;
}
function notify(msg,error=false) {
  clearTimeout(noticeTimer);
  $('notice').classList.toggle('error',error);
  $('notice').hidden=false;
  $('notice').textContent=String(msg).slice(0,240);
  noticeTimer=setTimeout(()=>$('notice').hidden=true,error?6500:3400);
}
function safe(fn) {
  return (...args)=>{try{return fn(...args)}catch(e){notify(e.message,true)}};
}
function call(layer,ops) {
  const raw=layer(typeof ops==='string'?ops:str(ops));
  const doc=parse(raw);
  if(!doc.ok||doc.invariant_errors.length) throw Error(doc.message||'区域索引校验失败');
  const bad=doc.results.find(r=>!r.ok);
  if(bad) throw Error(bad.message||bad.error);
  return {raw,rows:doc.results};
}
function current(layer) {return call(layer,[checkpoint]).rows[0].snapshot}
function join(layer,snapshot,rawPoints) {
  const ids=snapshot.regions.features.map(f=>f.id).sort((a,b)=>b-a);
  const options={op:'join',include_boundary:$('edges').checked,assignment:'unique'};
  if(dataset==='delivery' && !sampleFile) {
    options.weight_property='load';
    if(ids.length){options.assignment='priority';options.priority=ids}
  }
  // Keep point IDs and all user properties verbatim until MoonBit validates
  // them. Never re-encode the report for download using host Number.
  const result=call(layer,'['+str(options).slice(0,-1)+',"points":'+rawPoints+'}]');
  return [result.rows[0],result.raw];
}
function refresh() {
  [joined,joinRaw]=join(live,snap,points);
  const rows=joined.points.features, missing=rows.filter(f=>!f.moon_geo.assigned.length).length;
  const count=rows.length;
  const rate=count?(count-missing)/count:0;
  const badge=document.createElement('span');
  const total=document.createElement('strong');
  total.textContent=count-missing;
  badge.append(total,' / '+count+' 个点已分配');
  const percent=document.createElement('b');
  percent.textContent=count?(100*rate).toFixed(1)+'%':'—';
  $('counts').replaceChildren(badge,percent);
  $('bar').style.width=(100*rate)+'%';
  $('bar').parentElement.style.background=count?'#ec9250':'#dbe5e2';
  $('rev').textContent='版本 '+snap.revision;
  $('outside').textContent=missing?'定位未分配点 ('+missing+') ↗':count?'全部已分配':'可导入点集';
  $('outside').disabled=missing===0;
  $('report').disabled=!count;
  $('undo').disabled=!undo;
  $('scenario').hidden=dataset==='own';
  $('scenario').textContent=dataset==='delivery'?'预览配送区拆分':'预览两省暂停服务';
  const ids=joined.summary.regions.map(g=>g.id);
  $('scenario').disabled=dataset==='delivery'?(!ids.includes(7)||ids.includes(11)||ids.includes(12)):(!ids.includes(2)||!ids.includes(9));
  $('source').textContent=dataset==='za'?'Natural Earth · 平面分析示例，服务暂停为模拟。':dataset==='delivery'&&!sampleFile?'人工数据 · 重叠点优先分配给较大编号。':'仅处理本机文件。只分配唯一命中的点。';
  $('credit').textContent=dataset==='za'?'Natural Earth  /  平面经纬度':'MoonGeo  /  本地平面';
  $('layerTitle').textContent='区域 ('+ids.length+')';
  $('layers').replaceChildren();
  for(const item of joined.summary.regions){
    const b=document.createElement('button'),dot=document.createElement('i'), name=document.createElement('span'),n=document.createElement('small');
    b.className='layer'; b.dataset.id=item.id; dot.style.background=color(item.id);
    name.textContent=names(item.id);n.textContent=item.count;
    b.title='编号 '+item.id+' · '+item.count+' 个点 · 权重 '+item.weight;
    b.append(dot,name,n);
    b.onclick=safe(()=>{
      cancel();selected=item.id;cursor=null;
      const geo=snap.regions.features.find(f=>f.id===selected).geometry;
      fit(geo);showLayer(item);highlight();draw();
    });
    $('layers').append(b);
  }
  if(selected!=null&&!ids.includes(selected)) selected=null;
  highlight();
  unassigned=0;
}
function highlight() {
  for(const b of $('layers').children) b.setAttribute('aria-pressed',String(Number(b.dataset.id)===selected));
  $('edit').disabled=$('remove').disabled=selected==null;
}
function details(type,heading,sub,status,warn,ids) {
  $('result').hidden=false;
  $('kind').textContent=type;
  $('place').textContent=heading;
  $('coordinates').textContent=sub;
  $('status').textContent=status;
  $('status').classList.toggle('warn',warn);
  $('match').replaceChildren();
  if(!ids.length)$('match').textContent='未命中区域，保留原始坐标';
  for(const id of ids){
    const chip=document.createElement('span'),dot=document.createElement('i');
    chip.className='chip';dot.style.background=color(id);
    chip.append(dot,names(id)+'  #'+id);
    $('match').append(chip);
  }
}
function showLayer(item) {
  details('当前区域',names(item.id),'分配 '+item.count+' 个点　权重 '+item.weight,
          '边界点 '+item.boundary_count,false,[item.id]);
}
function inspect(p,label='地图选点',sampleId=null) {
  const q=call(live,[{op:'query',point:p,include_boundary:$('edges').checked}]).rows[0];
  const boundary=q.decisions.some(d=>d.boundary!=null);
  const point=sampleId==null?null:joined.points.features.find(f=>f.id===sampleId);
  const status=point&&!point.moon_geo.assigned.length?'待核对':!q.hits.length?'未命中':boundary?'位于边界':q.hits.length>1?'多重命中':'区域内部';
  cursor={p,label,sampleId};
  selected=q.hits.length===1?q.hits[0]:null;
  const assignment=point&&q.hits.length>1&&point.moon_geo.assigned.length?' · 分配 #'+point.moon_geo.assigned.join(','):'';
  details('点归属　'+q.candidates+' 个候选',label,coord(p)+assignment,status,!q.hits.length||status==='待核对',q.hits);
  highlight();draw();
}
function visit(f) {
  const p=f.geometry.coordinates;
  const [x,y]=toScreen(p);
  if(x<35||x>width-35||y<75||y>height-48||(x<300&&y>height-215))mid=p.slice();
  const name=typeof f.properties?.name==='string'?f.properties.name.slice(0,70):'点位 '+f.id;
  inspect(p,name,f.id);
}
function open(raw,kind,filename='') {
  const next=engine.openLayer(raw);
  const fresh=current(next);  // don't lose the old layer on a rejected file
  const data=parse(raw);
  const newNames=new Map();
  for(const f of data.features||[]) if(typeof f.properties?.name==='string')newNames.set(f.id,f.properties.name.slice(0,80));
  const oldKind=dataset,oldFlag=sampleFile;
  const newPoints=kind==='za'?DATA.places:kind==='delivery'?DATA.orders:emptyPoints;
  dataset=kind;sampleFile=false;
  try { join(next,fresh,newPoints) }catch(e){dataset=oldKind;sampleFile=oldFlag;throw e}
  live=next;snap=fresh;points=newPoints;sourceNames=newNames;title=filename;
  cursor=null;selected=null;undo=null;cancel(false);
  $('dataset').options[2].hidden=kind!=='own';
  $('dataset').options[2].textContent=title||'本地文件';
  $('dataset').value=kind;
  refresh(); fit();
  if(kind==='za') visit(joined.points.features.find(f=>f.properties.name==='Bloemfontein'));
  else if(kind==='delivery') inspect([4,3],'拆分线上的订单',103);
  else { $('result').hidden=true;draw() }
}
function load(kind){open(kind==='za'?DATA.regions:str(delivery.regions),kind)}
function download(name,raw) {
  const url=URL.createObjectURL(new Blob([raw],{type:'application/json'}));
  const a=document.createElement('a');a.download=name;a.href=url;a.click();
  setTimeout(()=>URL.revokeObjectURL(url),2000);
}
function fileDialog(kind) {
  $('notice').hidden=true;
  $('file').dataset.kind=kind;$('file').value='';$('file').click();
}
$('file').onchange=async()=>{
  const file=$('file').files[0],kind=$('file').dataset.kind;
  if(!file)return;
  const atStart=snap;
  try{
    if(file.size>2*1024*1024)throw Error('交互示例只接受 2 MiB 以内的文件');
    const raw=new TextDecoder('utf-8',{fatal:true}).decode(await file.arrayBuffer());
    if(snap!==atStart)throw Error('读取时图层已更改，请重新选择文件');
    // Count vertices before constructing an interactive layer. Library validation
    // is quadratic in each ring. This check never rewrites numeric tokens.
    const shape=parse(raw);
    const fs=shape.type==='MoonGeoSnapshot'?shape.regions?.features:shape.features;
    if(!Array.isArray(fs)||fs.length>3000)throw Error('需要不超过 3,000 条记录的 FeatureCollection 或区域快照');
    let numbers=0;
    for(const feature of fs){
      const stack=[feature.geometry?.coordinates];
      while(stack.length){
        const v=stack.pop();
        if(Array.isArray(v)){
          if(v.length>3000)throw Error('单环或分量过多，请先简化');
          for(const child of v)stack.push(child);
        }else if(++numbers>30000)throw Error('交互示例最多接收 15,000 对坐标');
      }
    }
    if(kind==='points'){
      const prev=sampleFile; sampleFile=true;
      try{join(live,snap,raw)}catch(e){sampleFile=prev;throw e}
      cancel();points=raw;cursor=null;selected=null;$('result').hidden=true;refresh();fit();draw();
    }else open(raw,'own',file.name);
    notify('已载入 '+file.name);
  }catch(e){
    const message=e.message.includes('fractional')?'编号含有非整数，原图层已保留 · '+e.message:e.message;
    notify('未导入 · '+message,true);
  }
};
$('import').onclick=()=>fileDialog('regions');
$('samples').onclick=()=>fileDialog('points');
$('dataset').onchange=safe(()=>load($('dataset').value));
$('save').onclick=()=>download('MoonGeo-r'+snap.revision+'.json',str(snap));
$('report').onclick=()=>download('MoonGeo-points-r'+snap.revision+'.json',joinRaw);
$('outside').onclick=safe(()=>{
  cancel();
  const left=joined.points.features.filter(f=>!f.moon_geo.assigned.length);
  if(left.length)visit(left[(unassigned++)%left.length]);
});
$('visibility').onchange=()=>draw();
$('edges').onchange=safe(()=>{cancel();refresh();if(cursor)inspect(cursor.p,cursor.label,cursor.sampleId);else {if(selected!=null)showLayer(joined.summary.regions.find(x=>x.id===selected));draw()}});
const coord=([x,y])=>x.toFixed(5)+' , '+y.toFixed(5);
const originX=()=>width/2+(width>=900&&dataset==='za'?Math.min(100,width*.085):0);
const originY=()=>height/2+(width<550?-46:12);
const toScreen=([x,y])=>[(x-mid[0])*scale*factor+originX(),(mid[1]-y)*scale+originY()];
const toWorld=([x,y])=>[(x-originX())/scale/factor+mid[0],(originY()-y)/scale+mid[1]];
const canvasPoint=e=>[e.clientX-scene.getBoundingClientRect().x,e.clientY-scene.getBoundingClientRect().y];
function rings(g){return g.type==='Polygon'?g.coordinates:g.coordinates.flat()}
function extent(geometries){
  let x0=Infinity,y0=Infinity,x1=-Infinity,y1=-Infinity;
  for(const g of geometries)for(const ring of rings(g))for(const [x,y] of ring){
    x0=Math.min(x,x0);y0=Math.min(y,y0);x1=Math.max(x,x1);y1=Math.max(y,y1);
  }
  return Number.isFinite(x0)?[x0,y0,x1,y1]:[-5,-4,5,4];
}
function fit(geo) {
  width=Math.max(2,scene.clientWidth);height=Math.max(2,scene.clientHeight);
  let bounds=extent(geo?[geo]:snap.regions.features.map(f=>f.geometry));
  if(dataset==='za'&&!geo)bounds=[16.3,-35.1,33.1,-21.9];
  if(dataset==='za'&&geo&&geo.type==='MultiPolygon'&&selected===2)bounds=[17.5,-35,25,-30.2];
  const [a,b,c,d]=bounds;
  mid=[(a+c)/2,(b+d)/2];
  factor=dataset==='za'?0.88:1;
  scale=Math.max(0.1,Math.min((width-52-2*(originX()-width/2))/factor/(c-a),(height-(width<550?216:132))/(d-b),1e10));
  initial=scale;
  $('pointer').textContent=coord(mid);
}
function zoom(k,p=[width/2,height/2]){
  const a=toWorld(p);
  scale=Math.min(1e11,Math.max(initial/8,Math.min(initial*128,scale*k)));
  const b=toWorld(p);
  mid=[mid[0]+a[0]-b[0],mid[1]+a[1]-b[1]];
  draw();
}
function path(geom) {
  return rings(geom).map(r=>'M'+r.map(p=>toScreen(p).map(v=>v.toFixed(2)).join(',')).join('L')+'Z').join('');
}
function draw() {
  if(!snap)return;
  const root=document.createDocumentFragment();
  const za=dataset==='za';
  const line=(x,y,u,v,props)=>svg('line',{x1:x,y1:y,x2:u,y2:v,...props},root);
  const text=(x,y,value,props={})=>svg('text',{x,y,fill:'#334d52','font-size':12,'text-anchor':'middle',...props},root,value);
  if(za)for(const g of Object.values(DATA.context))svg('path',{d:path(g),fill:'#edf0e7',stroke:'#bfc9be','stroke-width':1.1,'fill-rule':'evenodd'},root);
  const step=2**Math.round(Math.log2(90/scale));
  const mark={stroke:'#416773','stroke-opacity':za?.12:.19,'stroke-dasharray':'2 4'};
  if(Number.isFinite(step)&&step>0) {
    const [x0,y0]=toWorld([0,height]);
    for(let j=0;j<Math.min(100,width/(scale*factor*step)+2);j++){
      const x=(Math.ceil(x0/step)+j)*step;
      const [u]=toScreen([x,0]);line(u,0,u,height,mark);
      if(za&&u>30&&u<width-30&&step>=.5)text(u,height-40,Math.abs(x)+'°'+(x<0?' W':' E'),{fill:'#658490','font-size':10});
    }
    for(let j=0;j<Math.min(100,height/(scale*step)+2);j++){
      const y=(Math.ceil(y0/step)+j)*step;
      const v=toScreen([0,y])[1];line(0,v,width,v,mark);
    }
  }
  const features=snap.regions.features;
  const uiStyle={stroke:'#f9fffe','stroke-width':3,'stroke-opacity':.8,'paint-order':'stroke','stroke-linejoin':'round','font-weight':600};
  for(const f of [...features].sort((a,b)=>Number(a.id===selected)-Number(b.id===selected))){
    const active=selected===f.id;
    svg('path',{d:path(f.geometry),fill:color(f.id),'fill-opacity':active?.98:.79,
      stroke:active?'#116552':'#f8fdfa','stroke-width':active?2.4:1.5,'stroke-linejoin':'round','fill-rule':'evenodd'},root);
  }
  if(za){
    for(const [x,y,s] of [[17.7,-26,'纳米比亚'],[24,-23.5,'博茨瓦纳'],[28.22,-29.55,'莱索托'],[34,-25,'莫桑比克'],[31.55,-26.58,'斯威士兰']]){
      const short=s==='莱索托'||s==='斯威士兰';
      const [u,v]=toScreen([x,y]);
      if((!short||scale>55)&&u>36&&u<width-36)text(u,v,s,{'letter-spacing':short?0:3,fill:'#83918b','font-size':short?10:12});
    }
    for(const [x,y,s] of [[16.9,-32.9,'大西洋'],[31.35,-33.5,'印度洋']])
      if(width>660)text(...toScreen([x,y]),s,{'letter-spacing':6,fill:'#7094a3','font-size':13});
  }
  const avoid=[];
  if(cursor&&!drawing){
    const [x,y]=toScreen(cursor.p);
    avoid.push([x,y-26,32],[x,y-9,24]);
  }
  for(const f of features){
    const [x0,y0,x1,y1]=extent([f.geometry]);
    const a=za?anchors[f.id-1]:null;
    const [x,y]=toScreen(a||[(x0+x1)/2,(y0+y1)/2]);
    let name=names(f.id);
    if(name.length>14)name=name.slice(0,13)+'…';
    const size=Math.min(15,Math.max(10,width/76));
    const w=name.length*size+8;
    if((x1-x0)*scale*factor<w*.8||x<w/2||x>width-w/2||avoid.some(([u,v,n])=>Math.abs(u-x)<(w+n)/2&&Math.abs(v-y)<21))continue;
    avoid.push([x,y,w]);
    text(x,y+3,name,{...uiStyle,'font-size':size,'stroke-width':3.8});
  }
  if(pending?.projected) {
    for(const feat of features.filter(f=>pending.removed.includes(f.id)))
      svg('path',{d:path(feat.geometry),stroke:'#b94a2b',fill:'#f29575','fill-rule':'evenodd','fill-opacity':.43,'stroke-dasharray':'7 5','stroke-width':2.5},root);
    for(const feat of pending.projected.regions.features.filter(f=>pending.updated.includes(f.id)))
      svg('path',{d:path(feat.geometry),fill:color(feat.id),'fill-opacity':.66,'fill-rule':'evenodd',stroke:'#097562','stroke-width':2.6,'stroke-dasharray':'6 3'},root);
  }
  if($('visibility').checked){
    for(const [i,f] of joined.points.features.entries()){
      const [x,y]=toScreen(f.geometry.coordinates);
      if(x<0||x>width||y<0||y>height)continue;
      const changed=previewIds.has(i),missing=!f.moon_geo.assigned.length;
      const group=svg('g',{'data-sample':i,class:'city'},root);
      svg('title',{},group,typeof f.properties?.name==='string'?f.properties.name:'点位 '+f.id);
      if(missing||changed)svg('circle',{cx:x,cy:y,r:10,fill:'#ef6f32',opacity:.29},group);
      const large=!za || scale>84;
      svg('circle',{cx:x,cy:y,r:missing||changed?5.6:large?4.5:3.2,fill:missing||changed?'#db5923':'#163b46',stroke:'white','stroke-width':1.3},group);
      if(!za || scale>115 || missing || width>650&&['Cape Town','Durban','Johannesburg','Pretoria','Port Elizabeth'].includes(f.properties?.name)) {
        const name=typeof f.properties?.name==='string'?f.properties.name.slice(0,22):'#'+f.id;
        const n=name.length*6.1+3;
        for (const offset of [16,-10,29]){
          const u=x,v=y+offset;
          if(avoid.some(([a,b,w])=>Math.abs(a-u)<(n+w)/2&&Math.abs(b-v)<16))continue;
          text(u,v,name,{...uiStyle,'font-size':11,fill:missing?'#a43e14':'#264450'});avoid.push([u,v,n]);break;
        }
      }
    }
  }
  if(drawing){
    const ps=drawing.vertices.map(toScreen);
    if(ps.length)svg('polyline',{points:ps.map(p=>p.join(',')).join(' '),stroke:'#113f4b','stroke-width':2.3,'stroke-dasharray':'5 3',fill:'#ffffff66'},root);
    ps.forEach(([cx,cy])=>svg('circle',{cx,cy,r:5,fill:'white',stroke:'#086451','stroke-width':2},root));
  }else if(cursor){
    const [x,y]=toScreen(cursor.p);
    const group=svg('g',{transform:'translate('+x+','+y+')','pointer-events':'none'},root);
    svg('ellipse',{rx:9,ry:4,fill:'#20413d55'},group);
    svg('path',{d:'M0 0C-3-5-14-16-14-24a14 14 0 1 1 28 0C14-16 3-5 0 0Z',stroke:'white','stroke-width':2,fill:'#103f42'},group);
    svg('circle',{cy:-24,r:5,fill:'#fefbf1'},group);
  }
  scene.replaceChildren(root);
}
function resetView(){fit();draw()}
$('fit').onclick=$('all').onclick=resetView;
$('plus').onclick=()=>zoom(1.4);
$('minus').onclick=()=>zoom(1/1.4);
scene.addEventListener('wheel',e=>{e.preventDefault();zoom(e.deltaY<0?1.18:1/1.18,canvasPoint(e))},{passive:false});
scene.onpointerdown=e=>{
  if(e.button!==0||drag)return;
  drag={start:canvasPoint(e),from:mid.slice(),sample:e.target.closest('[data-sample]')?.dataset.sample,id:e.pointerId};
  scene.setPointerCapture(e.pointerId);
};
scene.onpointermove=e=>{
  const p=canvasPoint(e);
  $('pointer').textContent=coord(toWorld(p));
  if(!drag||drag.id!==e.pointerId)return;
  const dx=p[0]-drag.start[0],dy=p[1]-drag.start[1];
  if(Math.abs(dx)+Math.abs(dy)>5)drag.moved=true;
  if(drag.moved){
    scene.classList.add('drag');
    mid=[drag.from[0]-dx/scale/factor,drag.from[1]+dy/scale];
    draw();
  }
};
scene.onlostpointercapture=scene.onpointercancel=()=>{drag=null;scene.classList.remove('drag')};
scene.onpointerup=safe(e=>{
  if(!drag||drag.id!==e.pointerId)return;
  const old=drag;drag=null;scene.classList.remove('drag');
  if(old.moved||pending)return;
  const pt=toWorld(canvasPoint(e));
  if(drawing){
    if(drawing.vertices.length>=2999)throw Error('绘制顶点已达上限');
    drawing.vertices.push(pt);updateDraft();draw();
  } else {
    cancel(false);
    if(old.sample!=null)visit(joined.points.features[Number(old.sample)]);
    else inspect(pt);
  }
});
new ResizeObserver(()=>{if(snap&&width!==scene.clientWidth||snap&&height!==scene.clientHeight)resetView()}).observe(scene);
function tool(id) {
  for(const b of document.querySelectorAll('nav button')) b.classList.toggle('chosen',b.id===id);
}
function cancel(redraw=true) {
  drawing=pending=null;
  previewIds.clear();
  $('dialog').hidden=$('confirmBar').hidden=$('drawBar').hidden=true;
  $('result').hidden=!cursor&&selected==null;
  tool('query');
  if(redraw)draw();
}
function panel(title,body) {
  $('result').hidden=true;
  $('caption').textContent=title;
  $('details').textContent=body;
  $('dialog').hidden=false;
  $('dialog').scrollTop=0;
  if(matchMedia('(max-width:840px)').matches)$('dialog').scrollIntoView({block:'nearest'});
}
function draft(edit) {
  cancel();
  drawing={vertices:[],op:edit?'replace':'insert'};
  tool(edit?'edit':'add');
  $('newId').disabled=edit;
  $('newId').value=edit?String(selected):'';
  $('drawBar').hidden=false;
  updateDraft();draw();
  if(!edit)$('newId').focus({preventScroll:true});
}
function updateDraft() {
  const n=drawing.vertices.length,edit=drawing.op==='replace';
  panel((edit?'重绘区域':'新增区域')+' · '+n+' 个顶点',
    '依次点按地图，至少 3 个顶点。自动闭合。'+(edit?'将替换整个区域，原孔洞和其他分量会被移除。':''));
  $('pop').disabled=n===0;
  $('preview').disabled=n<3;
}
$('close').onclick=$('cancel').onclick=$('query').onclick=cancel;
document.addEventListener('keydown',e=>{if(e.key==='Escape')cancel()});
$('add').onclick=()=>draft(false);
$('edit').onclick=()=>draft(true);
$('pop').onclick=()=>{drawing.vertices.pop();updateDraft();draw()};
$('preview').onclick=safe(()=>{
  const token=$('newId').value.trim();
  if(!numberOK.test(token))throw Error('请输入 JSON 数字形式的整数编号');
  const ring=drawing.vertices.slice();
  ring.push(ring[0]);
  // Only one number token is accepted. The core validates the exact integer
  // and range, without a trip through the browser's floating point parser.
  const geometry=str({type:'Polygon',coordinates:[ring]});
  const feature='{"type":"Feature","id":'+token+',"properties":null,"geometry":'+geometry+'}';
  preview('[{"op":"'+drawing.op+'","regions":{"type":"FeatureCollection","features":['+feature+']}}]',
    (drawing.op==='insert'?'新增':'重绘')+'区域 '+token);
});
$('remove').onclick=safe(()=>{
  cancel();preview(str([{op:'remove',id:selected}]),'删除 '+names(selected));tool('remove');
});
$('scenario').onclick=safe(()=>{
  cancel();fit();draw();
  const changes=dataset==='za'?[{op:'remove',id:2},{op:'remove',id:9}]:delivery.operations[3].changes;
  preview(str(changes),dataset==='za'?'暂停西开普、东开普服务':'拆分配送区，保留院落孔洞');
});
function preview(changes,heading) {
  const req={op:'preview',expected_revision:snap.revision,include_boundary:$('edges').checked,
    points:joined.points.features.map(f=>f.geometry.coordinates)};
  const request=op=>'['+str(op).slice(0,-1)+',"changes":'+changes+'}]';
  const info=call(live,request(req)).rows[0];
  const batch=request({op:'batch',expected_revision:snap.revision});
  // Evaluate assignment policies in an isolated copy, preserving the live tree.
  const staging=engine.openLayer(str(snap));
  call(staging,batch);
  const projected=current(staging);
  const [future]=join(staging,projected,points);
  if(info.projected_revision!==projected.revision||str(current(live))!==str(snap))
    throw Error('预览版本不一致，已停止提交');
  const {inserted,removed,replaced}=info.diff;
  if(!inserted.length&&!removed.length&&!replaced.length)throw Error('区域几何没有变化');
  pending={batch,projected,removed,updated:[...inserted,...replaced]};
  drawing=null;
  previewIds=new Set(info.impact.changes.map(c=>c.sample));
  const prev=joined.points.features, next=future.points.features;
  const assigned=fs=>fs.filter(f=>f.moon_geo.assigned.length).length;
  const changesByPoint=[];
  for(let i=0;i<prev.length;i++){
    const a=prev[i].moon_geo.assigned,b=next[i].moon_geo.assigned;
    if(str(a)===str(b))continue;
    const name=typeof prev[i].properties?.name==='string'?prev[i].properties.name.slice(0,22):'#'+prev[i].id;
    changesByPoint.push(name+'　'+(a.join(',')||'无')+' → '+(b.join(',')||'无'));
  }
  panel(heading,[
    '仅预览 · 当前版本 '+snap.revision+'，提交后 '+projected.revision,
    '命中变化 '+previewIds.size+' 个点 · 分配变化 '+changesByPoint.length+' 个点',
    '已分配 '+assigned(prev)+' → '+assigned(next)+' / '+prev.length,
    ...changesByPoint.slice(0,3),...(changesByPoint.length>3?['另有 '+(changesByPoint.length-3)+' 个点']:[])
  ].join('\n'));
  $('drawBar').hidden=true;
  $('confirmBar').hidden=false;
  draw();
}
function finish(message) {
  snap=current(live);
  cancel();refresh();
  if(cursor)inspect(cursor.p,cursor.label,cursor.sampleId);
  else if(selected!=null)showLayer(joined.summary.regions.find(f=>f.id===selected));
  else $('result').hidden=true;
  draw();notify(message+' · 版本 '+snap.revision);
}
$('apply').onclick=safe(()=>{
  const before=snap;
  call(live,pending.batch);
  undo=before;
  finish('已提交修改');
});
$('undo').onclick=safe(()=>{
  call(live,[{op:'restore',expected_revision:snap.revision,snapshot:undo}]);
  undo=null;finish('已恢复上一次编辑前的区域');
});
$('regression').onclick=safe(()=>{
  cancel();
  const invalid=parse(engine.run(DATA.regression));
  const control=parse(engine.run(DATA.regression.replace('1.0000000000000001','100e-2')));
  const check=(r,success)=>r.ok&&!r.invariant_errors.length&&r.results.length===3&&
    r.results[0].ok&&str(r.results[0].hits)==='[1]'&&r.results[1].ok===success&&
    r.results[2].ok&&str(r.results[2].hits)===(success?'[]':'[1]')&&r.revision===(success?2:1);
  if(!check(invalid,false)||!check(control,true)||invalid.results[1].message!=='expected integer')
    throw Error('未得到预期的删除结果，请查看测试输出');
  const line=r=>str(r.results[0].hits)+' → '+str(r.results[2].hits)+'，版本 '+r.revision;
  panel('误删回归通过',[
    '两次独立载入区域 1，查询点 (1, 1)。',
    '1.0000000000000001　拒绝删除',line(invalid),
    '100e-2　精确等于 1，允许删除',line(control),
    '当前图层保留在版本 '+snap.revision+'。'
  ].join('\n'));
});
load('za');
})();
