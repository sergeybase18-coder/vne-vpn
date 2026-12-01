// Перенесено из утверждённого прототипа prototype/web/index.html (математика без изменений).
// Flutter FragmentProgram: порядок uniform-ов = порядок setFloat в Dart.
#version 460 core
#include <flutter/runtime_effect.glsl>
precision highp float;
out vec4 o;
uniform vec2 uRes;      // px
uniform float uHY;      // верх горизонта, px сверху
uniform float uU;       // масштабная единица, px
float h13(vec3 p){p=fract(p*.1031);p+=dot(p,p.zyx+31.32);return fract((p.x+p.y)*p.z);}
float h12(vec2 p){vec3 q=fract(vec3(p.xyx)*.1031);q+=dot(q,q.yzx+33.33);return fract((q.x+q.y)*q.z);}
float vn(vec3 x){vec3 i=floor(x),f=fract(x);f=f*f*(3.-2.*f);
 return mix(mix(mix(h13(i),h13(i+vec3(1,0,0)),f.x),mix(h13(i+vec3(0,1,0)),h13(i+vec3(1,1,0)),f.x),f.y),
            mix(mix(h13(i+vec3(0,0,1)),h13(i+vec3(1,0,1)),f.x),mix(h13(i+vec3(0,1,1)),h13(i+vec3(1,1,1)),f.x),f.y),f.z);}
float fbm(vec2 p){float a=.5,s=0.;for(int i=0;i<5;i++){s+=a*vn(vec3(p,1.7));p=p*2.07+vec2(13.1,7.7);a*=.5;}return s;}
float stars(vec2 p,float cell,float th,float sz){
  vec2 c=floor(p/cell); float h=h12(c); if(h<th) return 0.;
  vec2 j=vec2(h12(c+11.3),h12(c+27.1))*.8+.1; vec2 d=p-(c+j)*cell;
  float b=pow((h-th)/(1.-th),2.); return b*exp(-dot(d,d)/(sz*sz));
}
void main(){
  vec2 p=FlutterFragCoord().xy;   // Flutter: y уже вниз
  float W=uRes.x,H=uRes.y;
  vec2 n=p/uU;
  // космос
  vec3 col=mix(vec3(.018,.02,.045),vec3(.01,.012,.028),clamp(p.y/H,0.,1.));
  float neb=fbm(n*1.6+vec2(3.,1.));
  float band=exp(-pow((p.y/H*1.7-(1.-p.x/W)*.9+.05),2.)*9.);           // диагональная полоса справа-сверху
  float tl=exp(-dot(n-vec2(.35,.1)*W/uU,n-vec2(.35,.1)*W/uU)*1.2);      // облачко слева-сверху
  col+=vec3(.30,.16,.55)*pow(neb,3.6)*(band*1.3+tl*.35)*.9;
  col+=vec3(.12,.10,.32)*pow(fbm(n*4.+9.),4.)*band;
  float sd=max(W,H)/900.;
  float s=stars(p,7.*sd,.965,.6*sd)*.8+stars(p,19.*sd,.97,1.0*sd)*1.2+stars(p,61.*sd,.95,1.6*sd)*1.6;
  s+=stars(p,5.*sd,.93,.55*sd)*band*1.2;
  col+=vec3(.85,.85,1.)*s;
  // Земля
  float ER=max(W,700.)*2.7; vec2 ec=vec2(W*.5,uHY+ER);
  float d=(length(p-ec)-ER)/uU; float xr=(p.x-W*.5)/W;
  vec3 atm=mix(vec3(1.,.55,.5),vec3(.85,.9,1.),smoothstep(-.5,-.15,xr));
  atm=mix(atm,vec3(.5,.65,1.),smoothstep(.1,.5,xr));
  float edgeBoost=.75+.6*exp(-xr*xr*10.)+.5*smoothstep(-.3,-.5,xr);
  if(d>0.){
    col+=atm*(exp(-d*55.)*1.25+exp(-d*12.)*.45+exp(-d*4.)*.10)*edgeBoost;
    col+=vec3(.35,.28,.75)*exp(-d*2.6)*.10;
  }else{
    float dd=-d;
    vec3 surf=vec3(.018,.026,.055)+vec3(.05,.07,.12)*fbm(vec2(p.x/uU*2.2,dd*9.))*exp(-dd*2.2);
    surf+=atm*(exp(-dd*45.)*.85+exp(-dd*8.)*.12)*edgeBoost;
    surf+=vec3(.25,.35,.7)*exp(-dd*7.)*.10;
    col=mix(col,surf,smoothstep(0.,.004,dd));
    col*=mix(1.,.55,smoothstep(.1,.9,dd));
  }
  col*=1.-.35*pow(length((p/vec2(W,H))-.5)*1.25,2.);
  col+=(h12(p+.5)-.5)/255.;
  o=vec4(col,1.);
}
