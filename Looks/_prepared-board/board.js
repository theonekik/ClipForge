// Shared, original board renderer. The model can supply data, never executable code.
// All animation is a function of video time so scrubbing and parallel rendering agree.
(() => {
  "use strict";
  const p = window.__params || {}, r = window.boardRecipe, canvas = document.getElementById("board");
  const W = canvas.width = Number(p.width) || innerWidth, H = canvas.height = Number(p.height) || innerHeight;
  const c = canvas.getContext("2d"), S = Math.min(W,H), tall = H > W;
  const shots = (Array.isArray(p.shots) ? p.shots : []).filter(s => Number.isFinite(s.start) && Number.isFinite(s.end) && s.end > s.start);
  const duration = Number(p.duration) || (shots.length ? shots[shots.length-1].end : 0);
  const safe = (v,d) => Number.isFinite(v) ? Math.max(0,Math.min(.35,v)) : d;
  const yTop = H * (safe(p.safeTop,.05) + .045), yBot = H * (1-safe(p.safeBottom,.05)-.10);
  const x = W*.095, w = W-2*x, h = yBot-yTop;
  let boxes = [];
  const clean = (v,max=150) => typeof v === "string" ? v.replace(/\s+/g," ").trim().slice(0,max) : "";
  const words = (v) => clean(v,350).split(/\s+/).filter(Boolean);
  const clamp = (v,a,b) => Math.max(a,Math.min(b,v));
  function rect(x,y,w,h,color,stroke=null,rad=0) {
    c.beginPath(); c.roundRect(x,y,w,h,Math.min(rad,w/2,h/2)); c.fillStyle=color; c.fill();
    if(stroke){c.strokeStyle=stroke;c.lineWidth=Math.min(S*.0035,Math.min(w,h)*.055);c.stroke();}
  }
  function line(points,color,width=S*.008) {
    c.beginPath(); points.forEach(([a,b],i)=>i?c.lineTo(a,b):c.moveTo(a,b));
    c.strokeStyle=color;c.lineWidth=width;c.lineCap="round";c.lineJoin="round";c.stroke();
  }
  function circle(x,y,R,fill,stroke=null,width=S*.007) {
    c.beginPath();c.arc(x,y,R,0,Math.PI*2);if(fill){c.fillStyle=fill;c.fill();}
    if(stroke){c.strokeStyle=stroke;c.lineWidth=width;c.stroke();}
  }
  function font(size,weight=600) {
    c.font=weight+" "+size+"px "+(r.variant==="chalk" ? '"Chalkboard SE", system-ui, sans-serif' :
      r.variant==="paper" ? '"Marker Felt", system-ui, sans-serif' : '"Chalkboard SE", system-ui, sans-serif');
  }
  function wrap(value,maxWidth) {
    const lines=[];let row="";
    for(const word of words(value)){
      // Break an unusually long word instead of allowing it outside the frame.
      if(c.measureText(word).width>maxWidth){
        if(row){lines.push(row);row="";}
        let piece="";
        for(const ch of word){if(piece&&c.measureText(piece+ch).width>maxWidth){lines.push(piece);piece="";}piece+=ch;}
        row=piece;continue;
      }
      if(row&&c.measureText(row+" "+word).width>maxWidth){lines.push(row);row=word;}else row+=(row?" ":"")+word;
    }
    if(row)lines.push(row);return lines;
  }
  function label(value,cx,cy,maxW,maxH,desired,color=r.ink,weight=600){
    if(!value||maxH<=0)return;
    let size=desired, rows=[];
    for(let n=0;n<70;n++){font(size,weight);rows=wrap(value,maxW);if(rows.length*size*1.18<=maxH||size<=S*.017)break;size*=.94;}
    const step=size*1.18; c.fillStyle=color;c.textAlign="center";c.textBaseline="middle";
    rows.forEach((row,i)=>{
      const yy=cy+(i-(rows.length-1)/2)*step, m=c.measureText(row);
      c.fillText(row,cx,yy);
      boxes.push({text:row,x0:cx-m.width/2,x1:cx+m.width/2,y0:yy-size*.62,y1:yy+size*.62});
    });
  }
  // Topic illustrations, chosen from narration or a small, explicit semantic vocabulary.
  const icons=["clock","money","person","book","brain","shield","computer","growth","network","bulb","globe","heart","question","cat","phone"];
  const matches=[[/\b(time|minute|hour|second|clock|sleep)\b/i,"clock"],[/\b(money|price|cost|dollar|pay|bank|finance|invest)\b/i,"money"],
    [/\b(cat|cats|kitten)\b/i,"cat"],[/\b(phone|mobile|smartphone)\b/i,"phone"],[/\b(computer|software|code|ai|model|technology|program)\b/i,"computer"],
    [/\b(brain|think|memory|mind|learn)\b/i,"brain"],[/\b(security|safe|protect|shield)\b/i,"shield"],[/\b(book|read|school|study)\b/i,"book"],
    [/\b(grow|growth|increase|rise|chart)\b/i,"growth"],[/\b(network|connect|share|links|internet)\b/i,"network"],
    [/\b(earth|world|planet|global)\b/i,"globe"],[/\b(heart|love|health)\b/i,"heart"],[/\b(person|people|human|child|man|woman)\b/i,"person"]];
  function icon(name,cx,cy,size){
    c.save();c.translate(cx,cy);c.scale(size,size);
    const a=r.accent, b=r.ink, L=(pts,col=b,wd=.05)=>line(pts,col,wd);
    circle(0,0,.46,r.wash,null);
    if(name==="clock"){circle(0,0,.28,null,a,.045);L([[0,-.19],[0,0],[.13,.09]],b);}
    else if(name==="money"){circle(0,0,.29,null,a,.055);L([[.11,-.13],[-.11,-.13],[-.15,0],[.13,0],[.12,.14],[-.12,.14]],b);L([[0,-.22],[0,.22]],b,.035);}
    else if(name==="computer"){rect(-.31,-.25,.62,.39,r.panel,b,.035);L([[-.14,.25],[.14,.25]],a,.055);L([[0,.14],[0,.25]],b,.05);L([[-.16,-.12],[-.24,-.05],[-.16,.02]],a,.027);L([[.16,-.12],[.24,-.05],[.16,.02]],a,.027);}
    else if(name==="phone"){rect(-.18,-.3,.36,.6,r.panel,b,.05);L([[-.08,-.22],[.08,-.22]],a,.025);circle(0,.22,.025,a);}
    else if(name==="book"){L([[0,-.18],[-.29,-.24],[-.29,.19],[0,.25],[.29,.19],[.29,-.24],[0,-.18],[0,.25]],b,.043);L([[-.22,-.07],[-.07,-.03]],a,.035);L([[.07,-.03],[.22,-.07]],a,.035);}
    else if(name==="person"){circle(0,-.19,.115,null,a,.045);L([[0,-.06],[0,.15],[-.16,.31]],b);L([[0,.15],[.16,.31]],b);L([[-.22,.05],[0,-.04],[.22,.05]],b);}
    else if(name==="growth"){L([[-.3,-.28],[-.3,.28],[.31,.28]],b,.04);L([[-.22,.14],[-.05,-.03],[.08,.07],[.29,-.23]],a,.06);L([[.12,-.23],[.29,-.23],[.29,-.06]],a,.045);}
    else if(name==="network"){const nodes=[[-.26,-.17],[.24,-.24],[0,.25],[.29,.12]];nodes.forEach(n=>L([[0,0],n],b,.035));nodes.forEach(n=>circle(n[0],n[1],.075,r.panel,a,.035));circle(0,0,.095,a);}
    else if(name==="shield"){L([[-.24,-.2],[0,-.29],[.24,-.2],[.2,.1],[0,.29],[-.2,.1],[-.24,-.2]],b,.045);L([[-.1,0],[-.025,.09],[.13,-.09]],a,.052);}
    else if(name==="globe"){circle(0,0,.29,null,b,.045);c.beginPath();c.ellipse(0,0,.13,.29,0,0,Math.PI*2);c.strokeStyle=a;c.lineWidth=.035;c.stroke();L([[-.28,0],[.28,0]],a,.035);}
    else if(name==="heart"){c.beginPath();c.moveTo(0,.27);c.bezierCurveTo(-.52,-.02,-.22,-.42,0,-.14);c.bezierCurveTo(.22,-.42,.52,-.02,0,.27);c.strokeStyle=a;c.lineWidth=.05;c.stroke();}
    else if(name==="cat"){L([[-.29,0],[-.27,-.29],[-.09,-.17],[.09,-.17],[.27,-.29],[.29,0]],b,.045);c.beginPath();c.ellipse(0,.04,.29,.22,0,0,Math.PI*2);c.strokeStyle=b;c.lineWidth=.045;c.stroke();circle(-.1,.015,.025,a);circle(.1,.015,.025,a);L([[-.035,.09],[0,.13],[.035,.09]],a,.028);}
    else if(name==="brain"){for(const [a1,b1] of [[-.14,-.11],[.14,-.11],[-.14,.11],[.14,.11]])circle(a1,b1,.15,null,b,.037);L([[0,-.24],[0,.25]],a,.036);}
    else if(name==="question"){font(.55,700);c.fillStyle=a;c.textAlign="center";c.textBaseline="middle";c.fillText("?",0,.015);}
    else {circle(0,-.08,.2,null,a,.05);L([[-.1,.14],[.1,.14]],b,.042);L([[-.08,.21],[.08,.21]],b,.04);L([[0,-.28],[0,-.36]],b,.035);L([[-.25,-.22],[-.31,-.28]],b,.035);L([[.25,-.22],[.31,-.28]],b,.035);}
    c.restore();
  }
  function background(){
    c.fillStyle=r.background;c.fillRect(0,0,W,H);
    if(r.variant==="chalk"){
      rect(S*.02,S*.02,W-S*.04,H-S*.04,r.panel,r.frame,S*.006);
      // Repeatable chalk specks; no random state or frame-to-frame flicker.
      c.fillStyle=r.ink;c.globalAlpha=.045;
      for(let i=0;i<1000;i++){const a=(i*2654435761>>>0)%10000/10000,b=(i*1597334677>>>0)%10000/10000;c.fillRect(a*W,b*H,2,1);}
      c.globalAlpha=1;
    } else if(r.variant==="white") {
      const sheen=c.createLinearGradient(0,0,W,H);sheen.addColorStop(0,"#ffffff");sheen.addColorStop(.6,r.background);sheen.addColorStop(1,"#e4e8e8");c.fillStyle=sheen;c.fillRect(0,0,W,H);
      c.strokeStyle=r.frame;c.lineWidth=S*.014;c.strokeRect(S*.028,S*.028,W-S*.056,H-S*.056);
      rect(W*.75,H*.958,W*.12,S*.014,r.accent,null,S*.007);rect(W*.75,H*.958,W*.018,S*.014,r.ink,null,S*.007);
    } else {
      rect(S*.018,S*.018,W-S*.036,H-S*.036,r.panel,r.frame,S*.005);
      c.globalAlpha=.12;for(let i=0;i<120;i++){let a=((i*719)%997)/997,b=((i*337)%991)/991;c.fillStyle=r.frame;c.fillRect(a*W,b*H,S*.009,1);}c.globalAlpha=1;
    }
  }
  function shotAt(t) {
    const i=shots.findIndex(s=>t<s.end);
    return i<0?shots.length-1:i;
  }
  function render(t){
    boxes=[];background();
    if(!shots.length)return;
    const shot=shots[shotAt(t)];
    const text=clean(shot.text||"",350), title=clean(shot.headline,100)||text;
    const items=(Array.isArray(shot.items)?shot.items:[]).map(v=>clean(v,65)).filter(Boolean).slice(0,4);
    const numeric=text.match(/(?:[$€£]\s*)?\b\d[\d,]*(?:\.\d+)?(?:\s*%|\s*(?:million|billion|thousand)\b)?/i);
    // Accept only numbers actually present in the narration, not invented data.
    const value=clean(typeof shot.value==="number"?String(shot.value):shot.value,30);
    const number=value&&text.includes(value)?value:numeric?.[0];
    const chosen=icons.includes(shot.icon)?shot.icon:(matches.find(([re])=>re.test(text))?.[1]||(text.includes("?")?"question":"bulb"));
    const layout=(["process","compare","list"].includes(shot.layout)&&items.length>=2)?shot.layout:
      (shot.layout==="idea"||!number?"idea":"number");
    const motion=p.motion==="off"?1:clamp((t-shot.start)/.5,0,1), eased=1-(1-motion)**3;
    const center=x+w/2, headerH=h*.27, bodyY=yTop+headerH+h*.035, bodyH=h-headerH-h*.035;
    label(title,center,yTop+headerH*.49,w*.94,headerH*.91,S*(tall?.073:.083),r.ink,700);
    const half=w*.31;
    line([[center-half,yTop+headerH],[center-half+2*half*Math.max(.1,eased),yTop+headerH]],r.accent,S*.008);
    if(layout==="number"){
      rect(x+w*.08,bodyY+bodyH*.11,w*.84,bodyH*.78,r.wash,r.accent,S*.024);
      label(number,center,bodyY+bodyH*.50,w*.72,bodyH*.59,S*.23,r.accent,700);
    } else if(layout==="idea"){
      icon(chosen,center,bodyY+bodyH*.50,Math.min(w*.85,bodyH*.94)*(.96+.04*eased));
    } else {
      const n=layout==="compare"?2:items.length, vertical=tall||layout==="list", gap=S*.025;
      const bw=vertical?w*.90:(w-gap*(n-1))/n, bh=vertical?(bodyH-gap*(n-1))/n:bodyH*.78;
      for(let j=0;j<n;j++){
        const bx=vertical?center-bw/2:x+j*(bw+gap), by=vertical?bodyY+j*(bh+gap):bodyY+(bodyH-bh)*.5;
        rect(bx,by,bw,bh,r.wash,j%2===0?r.accent:r.ink,S*.018);
        label(items[j],bx+bw/2,by+bh/2,bw*.86,bh*.82,S*.062);
        if(layout==="process"&&j<n-1){
          if(vertical)line([[center,by+bh],[center,by+bh+gap*.75]],r.accent,S*.007);
          else line([[bx+bw,by+bh/2],[bx+bw+gap,by+bh/2]],r.accent,S*.006);
        }
      }
    }
    if(r.variant==="paper")label(String(shots.indexOf(shot)+1).padStart(2,"0"),W*.86,yTop-S*.014,W*.1,S*.05,S*.032,r.muted);
  }
  window.DUR=duration;
  window.EV=shots.map(s=>({t:s.start,sfx:r.variant==="chalk"?"tick":"pop",gain:-18}));
  // After the short entrance the frame is static; the native exporter can
  // reuse it rather than capturing the same canvas 30 times per second.
  window.__frameKey=t=>{
    const i=shotAt(t), shot=shots[i];
    return !shot ? "empty" : i+":"+(t-shot.start>=.5||p.motion==="off"?"hold":t);
  };
  window.render=render;
  window.TEXTS=t=>{render(t);return boxes;};
  render(0);window.READY=true;
})();
