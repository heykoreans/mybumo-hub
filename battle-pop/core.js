/* Battle Pop rules. No page access in here, so the same file runs in a test. */
const FIELD={w:360,h:520};
// n: how many arrive in one pick. band: 0 front, 1 middle, 2 back. fly: is not blocked by fighters on the ground.
const UNITS={
  chicken: {hp:28, dmg:7,  cd:.5, spd:52, range:0,  r:8, n:[12,15],band:0},
  knight:  {hp:95, dmg:14, cd:.8, spd:36, range:0,  r:11,n:[5,7],  band:0},
  bomb:    {hp:45, dmg:90, cd:1,  spd:48, range:0,  r:11,n:[3,3],  band:0,blast:58},
  bee:     {hp:38, dmg:7,  cd:.35,spd:105,range:0,  r:8, n:[8,10],  band:1,fly:true,hunts:'mage'},
  guardian:{hp:540,dmg:50, cd:1.4,spd:24, range:0,  r:22,n:[1,1],  band:0},
  dragon:  {hp:340,dmg:13, cd:.85,spd:40, range:70, r:18,n:[1,1],  band:1,fly:true,chain:4},
  healer:  {hp:400,dmg:14, cd:.8, spd:28, range:80, r:13,n:[1,1],  band:2,splash:10,shot:170,regen:20,aura:6},
  mage:    {hp:42, dmg:20, cd:1.5,spd:27, range:115,r:10,n:[3,3],  band:2,splash:24,shot:150},
  archer:  {hp:55, dmg:15, cd:.8,spd:30, range:130,r:10,n:[3,3],  band:2,shot:280}
};
// Who is strong against whom. A strong hit does more damage (BONUS).
const STRONG={
  chicken:['healer','guardian'],knight:['archer','bee'],bomb:['chicken','knight'],
  bee:['guardian','mage'],guardian:['dragon','bomb'],dragon:['knight','mage'],
  healer:['bee','archer'],mage:['chicken','knight'],archer:['bomb','dragon']
};
const WEAK={};for(const k in STRONG)for(const v of STRONG[k])(WEAK[v]=WEAK[v]||[]).push(k);
const BONUS=1.5,SPLASH=.5,STEP=1/60;
let BOOST=2,UPDMG=1.5;   // a shield or an upgrade multiplies health by BOOST; an upgrade multiplies damage by UPDMG
const STARS=3,COST={s:1,u:2};   // every battle each captain gets STARS to spend: a shield costs 1, an upgrade 2
// The Bunny Healer's potion shield: these attackers only do part of their damage to it.
const RESIST={healer:{knight:.55,bee:.35}};
// After RAGE_AT seconds every hit counts double and healing stops, so no battle drags on.
const RAGE_AT=35;let RAGE=1;
// The battle uses its own seeded random numbers and only + - * / and sqrt, so two devices
// that start from the same seed and the same picks play out exactly the same battle.
let RNG=Math.random;
function seedRng(seed){
  let a=seed>>>0;
  RNG=()=>{a=(a+0x6D2B79F5)|0;let t=Math.imul(a^(a>>>15),1|a);t=(t+Math.imul(t^(t>>>7),61|t))^t;return((t^(t>>>14))>>>0)/4294967296};
}
const rnd=(a,b)=>a+RNG()*(b-a);
const dist=(x,y)=>Math.sqrt(x*x+y*y);
const NOFX={pop(){},boom(){},burst(){},bolt(){},heal(){},rage(){}};
let UID=1;
function newState(){return{units:[],shots:[],time:0,clock:0,phase:'draft',winner:null}}
function makeOptions(){
  const keys=Object.keys(UNITS);
  for(let i=keys.length-1;i>0;i--){const j=Math.floor(Math.random()*(i+1));[keys[i],keys[j]]=[keys[j],keys[i]]}
  return keys.slice(0,3).map(type=>{const[a,b]=UNITS[type].n;return{type,n:a+Math.floor(Math.random()*(b-a+1))}});
}
// pos: where the captain dropped the group ({x,y} on the field). Without it the group gets a spot by its role.
// boost: {s:shield, u:upgraded form}. A shield means twice as many hits are needed (double health).
// The upgraded form also needs twice as many hits and hits harder (UPDMG).
function spawnGroup(S,team,type,n,pos,boost){
  const u=UNITS[type],sp=u.r*2.3,cols=Math.ceil(Math.sqrt(n*2)),rows=Math.ceil(n/cols),mid=FIELD.h/2;
  const sh=!!(boost&&boost.s),up=!!(boost&&boost.u),hp=u.hp*(sh?BOOST:1)*(up?BOOST:1);
  const half=(cols-1)/2*sp,lo=Math.min(half+u.r+12,FIELD.w/2),hi=Math.max(FIELD.w-half-u.r-12,FIELD.w/2);
  let cx,d0;
  if(pos){
    cx=Math.max(lo,Math.min(hi,pos.x));
    d0=Math.abs(pos.y-mid)-(rows-1)/2*sp;                       // distance of the front row from the middle line
    d0=Math.max(u.r+10,Math.min(mid-u.r-8-(rows-1)*sp,d0));
    if(d0<u.r+10)d0=u.r+10;
  }else{
    d0=u.band===0?rnd(34,80):u.band===1?rnd(95,140):rnd(150,205);
    cx=rnd(lo,hi);
  }
  for(let i=0;i<n;i++){
    const col=i%cols,row=Math.floor(i/cols),d=d0+row*sp;
    S.units.push({id:UID++,team,type,hp,maxhp:hp,base:u.hp,sh,up,dm:up?UPDMG:1,
      x:cx+(col-(cols-1)/2)*sp+rnd(-1.5,1.5),y:team===0?mid+d:mid-d,
      cd:rnd(0,u.cd),seek:0,pulse:rnd(0,1),tg:null,ax:0,ay:team===0?-1:1,lunge:0,flash:0,born:S.time+i*.02});
  }
}
function hitFor(from,e,base,dm){
  base*=dm||1;
  if(from==='guardian'&&e.type==='dragon')return Math.ceil(e.base/2); // two punches (four with a shield or as Thunder Dragon)
  const res=RESIST[e.type]&&RESIST[e.type][from];if(res)return base*res;
  return STRONG[from].includes(e.type)?base*BONUS:base;
}
function hurt(e,d){e.hp-=d*RAGE;e.flash=.12}
function splashHit(us,x,y,rad,from,base,team,skip){
  for(const e of us)if(e!==skip&&e.team!==team&&e.hp>0&&dist(e.x-x,e.y-y)<=rad+UNITS[e.type].r)hurt(e,hitFor(from,e,base));
}
function nearest(us,a){
  let best=null,bd=1e9,far=null,fd=1e9;
  const hunts=UNITS[a.type].hunts;
  for(const e of us){
    if(e.team===a.team||e.hp<=0)continue;
    const d=(e.x-a.x)**2+(e.y-a.y)**2;
    if(d<bd){bd=d;best=e}
    if(hunts===e.type&&d<fd){fd=d;far=e}
  }
  return far||best;
}
function step(S,dt,fx){
  fx=fx||NOFX;S.time+=dt;
  const us=S.units;
  if(S.phase==='battle'){
    S.clock+=dt;
    if(S.clock>=RAGE_AT&&!S.rage){S.rage=true;fx.rage()}
    RAGE=S.rage?2:1;
    for(const a of us){
      if(a.hp<=0)continue;
      const u=UNITS[a.type];
      a.cd-=dt;a.seek-=dt;
      if(u.regen&&!S.rage){
        a.hp=Math.min(a.maxhp,a.hp+u.regen*dt);a.pulse-=dt;
        if(a.pulse<=0){a.pulse=1;let any=false;
          for(const f of us)if(f!==a&&f.team===a.team&&f.hp>0&&f.hp<f.maxhp&&dist(f.x-a.x,f.y-a.y)<80){f.hp=Math.min(f.maxhp,f.hp+u.aura);any=true}
          if(any)fx.heal(a.x,a.y,80)}
      }
      if(!a.tg||a.tg.hp<=0||a.seek<=0){a.tg=nearest(us,a);a.seek=rnd(.25,.45)}
      const g=a.tg;if(!g)continue;
      const dx=g.x-a.x,dy=g.y-a.y,d=dist(dx,dy)||.01;
      a.ax=dx/d;a.ay=dy/d;
      if(d>u.range+u.r+UNITS[g.type].r+2){a.x+=a.ax*u.spd*dt;a.y+=a.ay*u.spd*dt}
      else if(u.blast){
        a.hp=0;a.boomed=true;fx.boom(a.x,a.y,u.blast,a.team);
        splashHit(us,a.x,a.y,u.blast,a.type,u.dmg*a.dm,a.team,null);
      }else if(a.cd<=0){
        a.cd=u.cd;a.lunge=1;
        if(u.chain){
          const hit=[g],pts=[[a.x,a.y],[g.x,g.y]];
          while(hit.length<u.chain){
            const last=hit[hit.length-1];let nx=null,nd=55*55;
            for(const e of us){if(e.team===a.team||e.hp<=0||hit.includes(e))continue;const q=(e.x-last.x)**2+(e.y-last.y)**2;if(q<nd){nd=q;nx=e}}
            if(!nx)break;hit.push(nx);pts.push([nx.x,nx.y]);
          }
          for(const e of hit)hurt(e,hitFor(a.type,e,u.dmg,a.dm));
          fx.bolt(pts);
        }
        else if(u.shot)S.shots.push({x:a.x,y:a.y,tg:g,tx:g.x,ty:g.y,team:a.team,type:a.type,dm:a.dm,ang:Math.atan2(dy,dx)});
        else hurt(g,hitFor(a.type,g,u.dmg,a.dm));
      }
    }
    for(const s of S.shots){
      const u=UNITS[s.type];
      if(s.tg.hp>0){s.tx=s.tg.x;s.ty=s.tg.y}
      const dx=s.tx-s.x,dy=s.ty-s.y,d=dist(dx,dy),mv=u.shot*dt;
      if(d<=mv+2){
        s.done=true;
        if(s.tg.hp>0)hurt(s.tg,hitFor(s.type,s.tg,u.dmg,s.dm));
        if(u.splash){splashHit(us,s.tx,s.ty,u.splash,s.type,u.dmg*SPLASH*s.dm,s.team,s.tg);fx.burst(s.tx,s.ty,u.splash,s.type)}
      }else{s.x+=dx/d*mv;s.y+=dy/d*mv;s.ang=Math.atan2(dy,dx)}
    }
    S.shots=S.shots.filter(s=>!s.done);
  }
  // keep bodies from stacking; bigger bodies get pushed less; flyers pass over the ground
  for(let i=0;i<us.length;i++){
    const a=us[i],ua=UNITS[a.type],ra=ua.r;
    for(let j=i+1;j<us.length;j++){
      const b=us[j],ub=UNITS[b.type];if(!ua.fly!==!ub.fly)continue;
      const rb=ub.r,dx=b.x-a.x,dy=b.y-a.y,min=ra+rb;
      if(Math.abs(dx)>=min||Math.abs(dy)>=min)continue;
      const d=dist(dx,dy);if(d>=min)continue;
      const nx=d>.01?dx/d:((a.id+b.id)%2?.6:-.6),ny=d>.01?dy/d:.8,push=(min-d)*.5,wa=rb/min,wb=ra/min;
      a.x-=nx*push*wa;a.y-=ny*push*wa;b.x+=nx*push*wb;b.y+=ny*push*wb;
    }
  }
  let n0=0,n1=0,h0=0,h1=0;
  for(const a of us){
    const r=UNITS[a.type].r;
    a.x=Math.max(r+5,Math.min(FIELD.w-r-5,a.x));a.y=Math.max(r+5,Math.min(FIELD.h-r-5,a.y));
    a.lunge=Math.max(0,a.lunge-dt*6);a.flash=Math.max(0,a.flash-dt);
    if(a.hp<=0){fx.pop(a);continue}
    if(a.team===0){n0++;h0+=a.hp/a.maxhp*UNITS[a.type].r}else{n1++;h1+=a.hp/a.maxhp*UNITS[a.type].r}
  }
  S.units=us.filter(a=>a.hp>0);
  if(S.phase==='battle'){
    if(!n0||!n1){S.phase='over';S.winner=n0?0:n1?1:-1}
    else if(S.clock>70){S.phase='over';S.winner=h0>h1?0:h1>h0?1:-1}
  }
}
// Build the field from scratch for a seed and a list of picks ({team,type,n} in pick order).
function buildMatch(seed,picks,animateLast){
  seedRng(seed);UID=1;RAGE=1;
  const S=newState();let lastFrom=0;
  for(const p of picks){lastFrom=S.units.length;spawnGroup(S,p.team,p.type,p.n,typeof p.x==='number'&&typeof p.y==='number'?p:null,p)}
  for(let i=0;i<90;i++)step(S,STEP);
  S.units.forEach((a,i)=>{a.born=animateLast&&i>=lastFrom?S.time+(i-lastFrom)*.02:-9});
  return S;
}
function teamStats(S){
  const o=[{n:0,hp:0},{n:0,hp:0}];
  for(const a of S.units){o[a.team].n++;o[a.team].hp+=a.hp}
  return o;
}
if(typeof module!=='undefined')module.exports={FIELD,UNITS,STRONG,WEAK,RESIST,STEP,newState,makeOptions,spawnGroup,step,teamStats,buildMatch,seedRng,STARS,COST,setBoost:b=>BOOST=b,setUpDmg:d=>UPDMG=d};
