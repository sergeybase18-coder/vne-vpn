// Перенесено из утверждённого прототипа prototype/web/index.html (математика без изменений).
// Flutter FragmentProgram: порядок uniform-ов = порядок setFloat в Dart.
#version 460 core
#include <flutter/runtime_effect.glsl>
precision highp float;
out vec4 o;
uniform vec2 uRes;
uniform vec3 uRot0; uniform vec3 uRot1; uniform vec3 uRot2;   // столбцы: объект -> мир
uniform vec3 uInv0; uniform vec3 uInv1; uniform vec3 uInv2;   // столбцы: мир -> объект
uniform vec3 uGlow;
uniform float uGlowAmt;
uniform float uEnergy;
uniform float uTanF;
uniform vec4 uRect;  // прямоугольник холста кольца в UV фоновой текстуры (x,y сверху-слева,w,h)
uniform sampler2D uBg;
mat3 uRot, uInv;

const float R=1.0;
const vec2  B=vec2(.098,.205);   // полутолщина (радиально), полувысота (вдоль оси)
const float CR=.092;             // скругление сечения
const float IOR=1.47;
const float CAMZ=4.2;

float h13(vec3 p){p=fract(p*.1031);p+=dot(p,p.zyx+31.32);return fract((p.x+p.y)*p.z);}
float vn(vec3 x){vec3 i=floor(x),f=fract(x);f=f*f*(3.-2.*f);
 return mix(mix(mix(h13(i),h13(i+vec3(1,0,0)),f.x),mix(h13(i+vec3(0,1,0)),h13(i+vec3(1,1,0)),f.x),f.y),
            mix(mix(h13(i+vec3(0,0,1)),h13(i+vec3(1,0,1)),f.x),mix(h13(i+vec3(0,1,1)),h13(i+vec3(1,1,1)),f.x),f.y),f.z);}

float sdRing(vec3 p){
  vec2 q=vec2(length(p.xz)-R,p.y);
  vec2 d=abs(q)-B+CR;
  return length(max(d,0.))+min(max(d.x,d.y),0.)-CR;
}
vec3 nrm(vec3 p){
  const vec2 k=vec2(1,-1); const float h=.0007;
  return normalize(k.xyy*sdRing(p+k.xyy*h)+k.yyx*sdRing(p+k.yyx*h)+k.yxy*sdRing(p+k.yxy*h)+k.xxx*sdRing(p+k.xxx*h));
}
// окружение для отражений (мировые координаты)
vec3 env(vec3 d){
  vec3 c=vec3(.012,.01,.03);
  c+=vec3(.28,.14,.5)*pow(vn(d*2.7+3.),3.)*.9;
  float hz=exp(-abs(d.y+.2)*10.);
  c+=mix(vec3(1.,.6,.7),vec3(.65,.75,1.),smoothstep(-.6,.4,d.x))*hz*.95;
  c+=vec3(1.,.96,1.)*pow(max(dot(d,normalize(vec3(-.55,.62,.55))),0.),48.)*3.4;
  c+=vec3(.95,.9,1.)*pow(max(dot(d,normalize(vec3(-.45,.55,.7))),0.),6.)*1.1;
  c+=vec3(.72,.62,1.)*pow(max(dot(d,normalize(vec3(.15,.95,.25))),0.),5.)*.9;
  c+=vec3(.45,.82,1.)*pow(max(dot(d,normalize(vec3(.85,.25,.45))),0.),10.)*1.7;
  c+=vec3(1.,.5,.85)*pow(max(dot(d,normalize(vec3(-.95,-.05,.3))),0.),8.)*1.5;
  c+=vec3(.6,.45,1.)*pow(max(dot(d,normalize(vec3(.3,-.5,.8))),0.),5.)*.7;
  c+=uGlow*uGlowAmt*.22*(.6+.4*d.y);
  return c;
}
vec3 spec(vec3 n,vec3 v){
  vec3 l1=normalize(vec3(-.55,.62,.55)),l2=normalize(vec3(.85,.25,.45)),l3=normalize(vec3(-.2,-.6,.7));
  return vec3(1.)*pow(max(dot(n,normalize(l1-v)),0.),320.)*5.
        +vec3(.6,.85,1.)*pow(max(dot(n,normalize(l2-v)),0.),180.)*2.2
        +vec3(.9,.7,1.)*pow(max(dot(n,normalize(l3-v)),0.),90.)*.7;
}
// «космические» прожилки внутри стекла (жёстко связаны с объектом)
vec3 inner(vec3 p){
  float a=vn(p*1.7+vec3(0,1.7,0));
  vec3 w=p*2.4+vec3(a*1.8,a*1.3,-a*1.5);                 // закрученная деформация — без «лесенки»
  float r=pow(1.-abs(2.*vn(w)-1.),9.);
  float r2=pow(1.-abs(2.*vn(w*1.8+7.)-1.),22.);
  float neb=pow(vn(p*3.2+4.),2.);
  vec3 c=mix(vec3(.55,.3,1.),vec3(.35,.62,1.),a)*(r*2.8+neb*1.4+.5)+vec3(1.,.88,1.)*r2*3.4;
  return mix(c,c*(.4+uGlow*1.4),.45*uGlowAmt)*(.75+uEnergy*.9);
}
vec2 toBgUV(vec2 f){ return vec2(uRect.x+f.x*uRect.z, uRect.y+(1.-f.y)*uRect.w); }
vec2 projectF(vec3 pW,vec3 dW){
  float s=(-7.-pW.z)/min(dW.z,-.05);
  vec3 q=pW+dW*s;
  vec2 sc=q.xy/(CAMZ-q.z)/uTanF;          // в единицах uv холста
  return (sc*uRes.y+uRes)*.5/uRes;        // 0..1, y вверх
}
void main(){
  uRot=mat3(uRot0,uRot1,uRot2); uInv=mat3(uInv0,uInv1,uInv2);
  vec2 fc=FlutterFragCoord().xy; fc.y=uRes.y-fc.y;   // Flutter: y вниз
  vec2 uv=(fc*2.-uRes)/uRes.y;
  vec3 roW=vec3(0,0,CAMZ), rdW=normalize(vec3(uv*uTanF,-1.));
  vec3 ro=uInv*roW, rd=uInv*rdW;
  float px=2.*uTanF/uRes.y;

  // ограничивающая сфера (с запасом под ореол)
  float b=dot(ro,rd), c=dot(ro,ro)-1.68*1.68, h=b*b-c;
  float minD=1e3, tMin=0.; bool hit=false; float t=0.;
  if(h>0.){
    t=-b-sqrt(h); float t1=-b+sqrt(h);
    for(int i=0;i<80;i++){
      float d=sdRing(ro+rd*t);
      if(d<minD){minD=d;tMin=t;}
      if(d<.0006*t){hit=true;break;}
      t+=d; if(t>t1)break;
    }
  }
  float pw=px*(hit?t:tMin);
  float cov=hit?1.:clamp(1.-minD/(pw*1.15),0.,1.);
  vec3 outc=vec3(0); float outa=0.;

  if(cov>0.){
    vec3 p=ro+rd*(hit?t:tMin);
    if(!hit) p-=nrm(p)*minD;
    vec3 dir=rd, light=vec3(0), thr=vec3(1), n2=vec3(0);
    for(int s=0;s<2;s++){
      vec3 n=nrm(p);
      vec3 nW=uRot*n, dW=uRot*dir;
      float ci=clamp(-dot(dir,n),0.,1.);
      float F=clamp(.04+.96*pow(1.-ci,4.),0.,1.)*1.2+.03;
      light+=thr*(F*env(reflect(dW,nW))+spec(nW,dW)+uGlow*uGlowAmt*pow(1.-ci,3.)*.85);
      thr*=1.-min(F,1.);
      vec3 rin=refract(dir,n,1./IOR);
      vec3 q=p-n*.002; float L=0.; vec3 em=vec3(0);
      for(int k=0;k<2;k++){
        float tt=0.;
        for(int i=0;i<36;i++){ float d=-sdRing(q+rin*tt); if(d<.0008)break; tt+=max(d,.003); }
        for(int j=0;j<4;j++){ em+=inner(q+rin*tt*(float(j)+.5)*.25)*tt*.25; }
        L+=tt; q+=rin*tt; n2=nrm(q);
        vec3 ro2=refract(rin,-n2,IOR);
        if(dot(ro2,ro2)<.5){ rin=reflect(rin,-n2); q-=n2*.002; continue; }
        rin=ro2; break;
      }
      vec3 ab=exp(-L*vec3(.32,.5,.16));
      light+=thr*vec3(.34,.26,.62)*(1.-exp(-L*2.2))*(.9+uGlowAmt);   // рассеяние света в толще стекла
      light+=thr*em*2.1*sqrt(ab);
      thr*=ab;
      dir=rin; p=q+n2*.003;
      if(s==1) break;
      float t2=.01; bool h2=false;
      for(int i=0;i<44;i++){ float d=sdRing(p+dir*t2); if(d<.0006){h2=true;break;} t2+=d; if(t2>3.2)break; }
      if(!h2) break;
      p+=dir*t2;
    }
    // фон через стекло: преломлённый луч + хроматическая дисперсия
    vec2 f0=fc/uRes;
    vec2 fp=projectF(uRot*p,uRot*dir);
    vec2 dv=fp-f0;
    vec3 dWo=uRot*dir;
    vec3 bg=vec3(texture(uBg,toBgUV(f0+dv*.93)).r, texture(uBg,toBgUV(f0+dv)).g, texture(uBg,toBgUV(f0+dv*1.08)).b);
    // лучи, ушедшие вбок/назад, видят окружение, а не край текстуры фона
    bg=mix(env(dWo)*.9, bg, smoothstep(-.05,-.5,dWo.z));
    vec3 lt=1.-exp(-light*1.05);
    outc=lt+thr*bg*1.08+thr*env(dWo)*.18;
    outa=1.;
  }
  // ореол состояния
  float halo=uGlowAmt*exp(-max(minD,0.)*6.5)*.5*smoothstep(1e3,1.,minD);
  vec3 hc=uGlow*halo;
  o=vec4(outc*cov+hc*(1.-cov), cov+halo*(1.-cov));
}
