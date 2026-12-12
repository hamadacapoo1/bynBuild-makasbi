import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'main.dart';

const chromeUA =
    'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

/// بصمة المتصفح المستخدمة. بتتاخد من محرك الصفحات الحقيقي اللي على الموبايل
/// (بنفس رقم إصدار Chrome الفعلي) علشان مواقع الكابتشا ماتلاقيش تعارض وترفض.
String userAgent = chromeUA;

Future<void> initUserAgent() async {
  try {
    final d = await InAppWebViewController.getDefaultUserAgent();
    final m = RegExp(r'Chrome/(\d+)').firstMatch(d);
    if (m != null) {
      userAgent = 'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 '
          '(KHTML, like Gecko) Chrome/${m.group(1)}.0.0.0 Mobile Safari/537.36';
    }
  } catch (_) {}
}

InAppWebViewSettings webSettings({bool multi = true}) => InAppWebViewSettings(
      userAgent: userAgent,
      // مايبعتش اسم البرنامج للمواقع (X-Requested-With) اللي بيخلّي الكابتشا ترفض
      requestedWithHeaderOriginAllowList: <String>{},
      javaScriptEnabled: true,
      javaScriptCanOpenWindowsAutomatically: true,
      supportMultipleWindows: multi,
      domStorageEnabled: true,
      databaseEnabled: true,
      thirdPartyCookiesEnabled: true,
      useShouldOverrideUrlLoading: true,
      useOnDownloadStart: true,
      mediaPlaybackRequiresUserGesture: false,
      allowsInlineMediaPlayback: true,
      supportZoom: true,
      builtInZoomControls: true,
      displayZoomControls: false,
      useWideViewPort: true,
      loadWithOverviewMode: true,
      mixedContentMode: MixedContentMode.MIXED_CONTENT_COMPATIBILITY_MODE,
      // دعم الإعلانات: مايمنعش مواقع الإعلانات ويسمح بالفيديو ملء الشاشة والكاش
      safeBrowsingEnabled: false,
      iframeAllowFullscreen: true,
      cacheEnabled: true,
      allowContentAccess: true,
      geolocationEnabled: true,
      useHybridComposition: true,
      // يخلّي صفحة المتصفح شغالة في الذاكرة وهو متصغّر فمايعيدش تحميلها
      rendererPriorityPolicy: RendererPriorityPolicy(
        rendererRequestedPriority: RendererPriority.RENDERER_PRIORITY_IMPORTANT,
        waivedWhenNotVisible: false,
      ),
    );

// ================= قراءة الرصيد =================
double? parseAmount(String? t) {
  if (t == null) return null;
  final m = RegExp(r'\d[\d .,]*').firstMatch(t.replaceAll('\u00a0', ' '));
  if (m == null) return null;
  var s = m.group(0)!.replaceAll(' ', '').replaceAll(RegExp(r'[.,]+$'), '');
  final lc = s.lastIndexOf(','), ld = s.lastIndexOf('.');
  if (lc >= 0 && ld >= 0) {
    s = lc > ld ? s.replaceAll('.', '').replaceAll(',', '.') : s.replaceAll(',', '');
  } else if (lc >= 0) {
    final many = ','.allMatches(s).length > 1;
    s = (many || s.length - lc - 1 == 3) ? s.replaceAll(',', '') : s.replaceAll(',', '.');
  } else if ('.'.allMatches(s).length > 1) {
    s = s.replaceAll('.', '');
  }
  return double.tryParse(s);
}

const _selJs = r'''function __sel(el){var p=[];while(el&&el.nodeType==1&&el!==document.body&&el!==document.documentElement){if(el.id){p.unshift('#'+CSS.escape(el.id));return p.join(' > ');}var i=1,s=el;while((s=s.previousElementSibling))if(s.tagName==el.tagName)i++;p.unshift(el.tagName.toLowerCase()+':nth-of-type('+i+')');el=el.parentElement;}return 'body > '+p.join(' > ');}''';

const pickJs = _selJs +
    r'''(function(){if(window.__pkh)return;var st=document.createElement('style');st.id='__pkst';st.textContent='*:hover{outline:2px dashed #16a34a !important}';(document.head||document.body).appendChild(st);window.__pkh=function(e){e.preventDefault();e.stopPropagation();window.__pkoff();var el=e.target;window.flutter_inappwebview.callHandler('pickBalance',__sel(el),(el.innerText||el.textContent||'').trim(),location.href);};window.__pkoff=function(){document.removeEventListener('click',window.__pkh,true);var s=document.getElementById('__pkst');if(s)s.remove();window.__pkh=null;};document.addEventListener('click',window.__pkh,true);})();''';

// بيراقب عنوان الصفحة (document.title) ويبلّغ البرنامج كل ما يتغيّر، حتى لو الموقع بيحرّكه
const titleWatchJs = r'''(function(){if(window.__ttw)return;window.__ttw=1;var last=null;function s(){var t=document.title||'';if(t!==last){last=t;try{window.flutter_inappwebview.callHandler('titleChanged',t);}catch(e){}}}s();try{var el=document.querySelector('title');if(el)new MutationObserver(s).observe(el,{childList:true,characterData:true,subtree:true});new MutationObserver(function(){var el2=document.querySelector('title');if(el2&&!window.__ttw2){window.__ttw2=1;new MutationObserver(s).observe(el2,{childList:true,characterData:true,subtree:true});}s();}).observe(document.head||document.documentElement,{childList:true,subtree:true});}catch(e){}setInterval(s,300);})();''';

const pickOffJs = 'if(window.__pkoff)window.__pkoff();';

// ===== زي المتصفح الحقيقي: التبويب الظاهر "مفتوح وعليه التركيز" والباقي "في الخلفية" =====
// الصفحة بتشوف حالة التبويب اللي البرنامج بيحددها (مش حالة أندرويد)، فعدّاد الإعلانات
// مايقفش لما تلمس الإعلان أو لما محرك الصفحة يتخبّى.
const visJs = r'''(function(){if(window.__vs)return;window.__vs=1;function A(){return window.__bact!==false;}
try{var D=Document.prototype;Object.defineProperty(D,'hidden',{configurable:true,get:function(){return !A();}});Object.defineProperty(D,'webkitHidden',{configurable:true,get:function(){return !A();}});Object.defineProperty(D,'visibilityState',{configurable:true,get:function(){return A()?'visible':'hidden';}});Object.defineProperty(D,'webkitVisibilityState',{configurable:true,get:function(){return A()?'visible':'hidden';}});D.hasFocus=function(){return A();};}catch(e){}
window.addEventListener('blur',function(e){if(e.target===window&&!e.__b)e.stopImmediatePropagation();},true);
window.addEventListener('focus',function(e){if(e.target===window&&!e.__b&&!A())e.stopImmediatePropagation();},true);
window.addEventListener('visibilitychange',function(e){if(!e.__b)e.stopImmediatePropagation();},true);
window.addEventListener('webkitvisibilitychange',function(e){if(!e.__b)e.stopImmediatePropagation();},true);
window.__bz0=function(){try{var z=+window.__bz||1,d=document,h=d.head||d.documentElement;if(!h)return;var m=d.querySelector('meta[name=viewport]');if(!m){if(z==1)return;m=d.createElement('meta');m.name='viewport';m.setAttribute('data-bo','');h.appendChild(m);}if(!m.hasAttribute('data-bo'))m.setAttribute('data-bo',m.getAttribute('content')||'');if(z==1){m.setAttribute('content',m.getAttribute('data-bo')||'width=device-width, initial-scale=1');return;}var w=Math.round((screen.width||360)/z),c='width='+w+', initial-scale='+z+', minimum-scale='+(z/4)+', maximum-scale=5, user-scalable=yes';if(m.getAttribute('content')!==c){window.__bzw=1;m.setAttribute('content',c);window.__bzw=0;}}catch(e){}};
window.__bz0();document.addEventListener('DOMContentLoaded',window.__bz0);window.addEventListener('load',window.__bz0);window.addEventListener('orientationchange',function(){setTimeout(window.__bz0,300);});
try{new MutationObserver(function(){if(window.__bzw||window.__bzt)return;window.__bzt=setTimeout(function(){window.__bzt=0;window.__bz0();},250);}).observe(document.documentElement,{childList:true,subtree:true,attributes:true,attributeFilter:['content']});}catch(e){}
window.__bset=function(a,z){window.__bz=z;window.__bz0();if(a===A())return;window.__bact=a;var v=new Event('visibilitychange',{bubbles:true});v.__b=1;document.dispatchEvent(v);var f=new Event(a?'focus':'blur');f.__b=1;window.dispatchEvent(f);};})();''';

/// حالة التبويب ونسبة العرض، بتتحقن أول ما أي صفحة تبدأ تحمل
UserScript stateScript(bool active, double zoom) => UserScript(
      groupName: 'bstate',
      source: 'window.__bact=$active;window.__bz=$zoom;window.__bz0&&window.__bz0();',
      injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
      forMainFrameOnly: true,
    );

final visScript = UserScript(
  groupName: 'bvis',
  source: visJs,
  injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
  forMainFrameOnly: true,
);

// بيلقط التكبير/التصغير بالصوابع (أو الضغطتين السريعتين) ويبلّغ البرنامج عشان يحفظه
const pinchJs = r'''(function(){if(window.__pz)return;window.__pz=1;var base=null,pinch=false,lt=0,tm=null;function Z(){var v=window.visualViewport;if(!v||!v.width)return null;return (screen.width||0)/v.width;}function done(){clearTimeout(tm);tm=setTimeout(function(){var z=Z();if(z&&base&&Math.abs(z-base)/base>0.04){try{window.flutter_inappwebview.callHandler('zoomChanged',z);}catch(e){}}base=null;pinch=false;},450);}document.addEventListener('touchstart',function(e){var n=Date.now();if(e.touches.length>=2||n-lt<350)pinch=true;lt=n;if(pinch&&base===null)base=Z();clearTimeout(tm);},{capture:true,passive:true});document.addEventListener('touchend',function(e){if(pinch&&e.touches.length===0)done();},{capture:true,passive:true});})();''';

final pinchScript = UserScript(
  groupName: 'bpinch',
  source: pinchJs,
  injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
  forMainFrameOnly: true,
);

const zoomKey = 'browser_zoom';

// يدوّر على الرصيد لوحده: عنصر فيه رقم وجنبه كلمة زي Balance / رصيد / Баланс
// أو الـ id/class بتاعه فيه balance.
const detectJs = _selJs +
    r'''(function(){var KW=/balance|баланс|رصيد|wallet|кошел|earning|заработ/i,NEG=/\bmin|\bmax|\bfee|commission|limit|threshold|\brate\b|мин|макс|комисс|лимит|أدنى|أقصى|رسوم|عمولة/i,best=null,bs=-1,all=document.querySelectorAll('body *');for(var i=0;i<all.length&&i<6000;i++){var e=all[i];if(/^(SCRIPT|STYLE|NOSCRIPT|svg|OPTION|SELECT)$/i.test(e.tagName))continue;var t=(e.innerText||e.textContent||'').trim();if(!t||t.length>40||!/\d/.test(t))continue;var cls=typeof e.className=='string'?e.className:'';var a=(e.id+' '+cls+' '+(e.getAttribute('title')||'')+' '+(e.getAttribute('data-original-title')||''));var p=e.parentElement,ctx=p?(p.innerText||p.textContent||'').slice(0,90):'';var s=0;if(KW.test(a))s+=5;if(KW.test(t))s+=3;else if(KW.test(ctx))s+=2;else{var pv=e.previousElementSibling;if(pv&&KW.test(pv.innerText||pv.textContent||''))s+=2;}if(s<2)continue;if(/[$₽€]|usd|rub|руб|trx|ltc|doge/i.test(t+' '+ctx))s+=1;if(NEG.test(t)||NEG.test(a))s-=5;else{var pv2=e.previousElementSibling;if(NEG.test(ctx.slice(0,40))||(pv2&&NEG.test(pv2.innerText||'')))s-=3;}if(e.children.length==0)s+=1;s-=t.length/40;if(s>bs){bs=s;best=e;}}if(!best)return null;return JSON.stringify({sel:__sel(best),text:(best.innerText||best.textContent||'').trim(),url:location.href});})()''';

// ===== تفاعل: الرقم اللي تحت عبارة "الأرباح المعتمدة المتاحة للسحب" =====
const _tfaLabel = r'الأرباح المعتمدة المتاحة للسحب';

/// لو الموقع ليه عبارة ثابتة بيتقري الرصيد اللي تحتها (تفاعل)، وإلا null
String? balanceLabel(String url) {
  final h = baseHost(url);
  if (h == 'tfa3al.com') return _tfaLabel;
  if (h == 'viefaucet.com') return 'balance';
  if (h == 'aviso.bz') return 'Основной счет';
  return null;
}

/// الصفحة اللي الرصيد بيتقري منها (الأصل صفحة السحب، وVieFaucet من الداشبورد)
String? balanceSource(Site s) {
  final h = baseHost(s.url);
  if (h == 'viefaucet.com') return 'https://viefaucet.com/app/dashboard';
  if (h == 'aviso.bz') return 'https://aviso.bz/payment'; // Aviso: من صفحة السحب بعد تسجيل الدخول
  return s.withdraw;
}

// VieFaucet: الرقم اللي جنب كلمة USDT فوق في الداشبورد
const _vieJs = _selJs +
    r'''(function(){var NUM=/^[^\d]{0,3}\d[\d\s.,]*[^\d]{0,6}$/,HAS=/\d[\d\s.,]*\s*usdt|usdt\s*[:\-]?\s*\d[\d\s.,]*/i,all=document.querySelectorAll('body *'),cands=[];function rc(e){return e.getBoundingClientRect();}function top(e){return rc(e).top+(window.pageYOffset||0);}for(var i=0;i<all.length;i++){var e=all[i];if(/^(SCRIPT|STYLE|NOSCRIPT|OPTION|SELECT)$/i.test(e.tagName))continue;var r=rc(e);if(r.width<=0||r.height<=0)continue;var t=(e.innerText||e.textContent||'').trim();if(!t||t.length>40||!/usdt/i.test(t))continue;var deeper=false;for(var k=0;k<e.children.length;k++){if(/usdt/i.test(e.children[k].textContent||'')){deeper=true;break;}}if(deeper)continue;cands.push(e);}cands.sort(function(a,b){return top(a)-top(b);});function out(el){return JSON.stringify({sel:__sel(el),text:(el.innerText||el.textContent||'').trim(),url:location.href});}for(var ci=0;ci<cands.length;ci++){var lab=cands[ci],lt=(lab.innerText||lab.textContent||'').trim();if(HAS.test(lt))return out(lab);var lr=rc(lab),lx=lr.left+lr.width/2,ly=lr.top+lr.height/2,node=lab.parentElement;for(var up=0;up<4&&node;up++){var q=node.querySelectorAll('*'),best=null,bd=1e9;for(var j=0;j<q.length;j++){var c=q[j];if(c===lab||lab.contains(c)||c.children.length>0)continue;var cr=rc(c);if(cr.width<=0||cr.height<=0)continue;var tx=(c.innerText||c.textContent||'').trim();if(!tx||tx.length>24||/usdt/i.test(tx)||!NUM.test(tx))continue;var dx=cr.left+cr.width/2-lx,dy=cr.top+cr.height/2-ly;if(Math.abs(dy)>60)continue;var d=Math.sqrt(dx*dx+dy*dy);if(d<bd){bd=d;best=c;}}if(best)return out(best);node=node.parentElement;}}return null;})()''';

// Aviso: الرقم اللي فوق عبارة "Основной счет" (الحساب الرئيسي) في القايمة الجانبية، مش الحساب الإعلاني
const _avisoJs = _selJs +
    r'''(function(){var RX=/Основной\s+счет/i,NUM=/^\s*\d[\d\s.,]*\s*(руб\.?|₽|rub)?\s*$/i,all=document.querySelectorAll('body *'),lab=null;for(var i=0;i<all.length;i++){var e=all[i];if(/^(SCRIPT|STYLE|NOSCRIPT|OPTION|SELECT)$/i.test(e.tagName))continue;var t=(e.textContent||'').trim();if(!RX.test(t)||t.length>40)continue;var deeper=false;for(var k=0;k<e.children.length;k++){if(RX.test(e.children[k].textContent||'')){deeper=true;break;}}if(deeper)continue;var r0=e.getBoundingClientRect();if(r0.width<=0||r0.height<=0)continue;lab=e;break;}if(!lab){var rows=document.querySelectorAll('td,th,div,span,label,p');for(var m=0;m<rows.length;m++){var rw=rows[m];if(rw.children.length>0)continue;if(!/^\s*Вывести:?\s*$/i.test(rw.textContent||''))continue;var cell=rw.nextElementSibling||(rw.parentElement&&rw.parentElement.nextElementSibling);var tt=cell?(cell.textContent||'').replace(/\u00a0/g,' ').trim():'';if(/^\d[\d\s.,]*\s*(руб\.?|₽)?$/i.test(tt))return JSON.stringify({sel:__sel(cell),text:tt,url:location.href});}return null;}var lr=lab.getBoundingClientRect(),lx=lr.left+lr.width/2,ly=lr.top+lr.height/2;var own=(lab.textContent||'').replace(RX,'').trim();if(NUM.test(own)&&/\d/.test(own))return JSON.stringify({sel:__sel(lab),text:own,url:location.href});var node=lab.parentElement;for(var up=0;up<4&&node;up++){var q=node.querySelectorAll('*'),best=null,bd=1e9;for(var j=0;j<q.length;j++){var c=q[j];if(c===lab||lab.contains(c)||c.contains(lab)||c.children.length>0)continue;var tx=(c.textContent||'').replace(/\u00a0/g,' ').trim();if(!tx||tx.length>24||!NUM.test(tx)||!/\d/.test(tx))continue;var cr=c.getBoundingClientRect();if(cr.width<=0||cr.height<=0)continue;var dy=Math.abs(cr.top+cr.height/2-ly),dx=Math.abs(cr.left+cr.width/2-lx);if(dy>70)continue;var d=dy+dx*0.2;if(d<bd){bd=d;best=c;}}if(best)return JSON.stringify({sel:__sel(best),text:(best.textContent||'').trim(),url:location.href});node=node.parentElement;}return null;})()''';

const _labelJs = _selJs +
    r'''(function(){function N(x){return (x||'').replace(/[\u064B-\u065F\u0640]/g,'').replace(/[أإآ]/g,'ا').replace(/ة/g,'ه').replace(/ى/g,'ي').replace(/\s+/g,' ').trim();}var RX=/الارباح المعتمده المتاحه للسحب/,all=document.querySelectorAll('body *'),lab=null;for(var i=0;i<all.length;i++){var e=all[i];if(/^(SCRIPT|STYLE|NOSCRIPT|OPTION|SELECT)$/i.test(e.tagName))continue;var t=N(e.textContent);if(!RX.test(t)||t.length>120)continue;var deeper=false;for(var k=0;k<e.children.length;k++){if(RX.test(N(e.children[k].textContent))){deeper=true;break;}}if(!deeper){lab=e;break;}}if(!lab)return null;var NUM=/^[^\d]{0,3}\d[\d\s.,]*[^\d]{0,6}$/;function pick(root){var q=root.querySelectorAll('*'),best=null;for(var j=0;j<q.length;j++){var c=q[j];if(c===lab||lab.contains(c)||c.children.length>0)continue;if(!(lab.compareDocumentPosition(c)&4))continue;var tx=(c.innerText||c.textContent||'').trim();if(tx&&tx.length<=20&&NUM.test(tx)){best=c;break;}}return best;}var own=N(lab.innerText||lab.textContent||'').replace(RX,'');if(/\d/.test(own)&&own.length<=20){return JSON.stringify({sel:__sel(lab),text:(lab.innerText||lab.textContent||'').replace(/[^\d.,\s]/g,' ').trim(),url:location.href});}var node=lab,found=null;for(var up=0;up<5&&node&&!found;up++){found=pick(node);node=node.parentElement;}if(!found)return null;return JSON.stringify({sel:__sel(found),text:(found.innerText||found.textContent||'').trim(),url:location.href});})()''';

Future<(double, String, String)?> detectByLabel(InAppWebViewController c, String url) async {
  try {
    final h = baseHost(url);
    final r = await c.evaluateJavascript(
        source: h == 'viefaucet.com' ? _vieJs : (h == 'aviso.bz' ? _avisoJs : _labelJs));
    if (r == null) return null;
    final m = jsonDecode(r.toString());
    final v = parseAmount(m['text']?.toString());
    return v == null ? null : (v, m['sel'].toString(), m['url'].toString());
  } catch (_) {
    return null;
  }
}

/// بيرجع (الرصيد، مكانه، رابط الصفحة) لو لقاه تلقائيًا
Future<(double, String, String)?> detectBalance(InAppWebViewController c) async {
  try {
    final r = await c.evaluateJavascript(source: detectJs);
    if (r == null) return null;
    final m = jsonDecode(r.toString());
    final v = parseAmount(m['text']?.toString());
    return v == null ? null : (v, m['sel'].toString(), m['url'].toString());
  } catch (_) {
    return null;
  }
}

String readJs(String sel) =>
    '(function(){var e=document.querySelector(${jsonEncode(sel)});return e?(e.innerText||e.textContent||"").trim():null;})()';

String baseHost(String url) => (Uri.tryParse(url)?.host ?? '').replaceFirst('www.', '');

/// هل الرابط ده هو نفس صفحة السحب المحددة (نفس الموقع والمسار والـ ?do=...)
bool samePage(String actual, String target) {
  final a = Uri.tryParse(actual), b = Uri.tryParse(target);
  if (a == null || b == null || baseHost(actual) != baseHost(target)) return false;
  String p(Uri u) => u.path.replaceAll(RegExp(r'/+$'), '');
  if (p(a) != p(b)) return false;
  return b.queryParameters.entries.every((e) => a.queryParameters[e.key] == e.value);
}

// متسجّل دخول = في لينك خروج، أو مفيش خانة باسورد ظاهرة (يعني مش صفحة تسجيل دخول)
const loggedJs = r'''(function(){var L=/logout|log-out|signout|sign-out|exit|выход|خروج/i,a=document.querySelectorAll('a,button,form');for(var i=0;i<a.length;i++){var e=a[i];if(L.test((e.getAttribute('href')||'')+' '+(e.getAttribute('action')||'')+' '+(e.innerText||'').slice(0,30)))return true;}var p=document.querySelectorAll('input[type=password]');for(var j=0;j<p.length;j++){if(p[j].offsetParent!==null)return false;}return true;})()''';

/// يتأكد إن الصفحة دي هي صفحة السحب ومتسجّل دخول فيها
Future<bool> readyToRead(InAppWebViewController c, String target) async {
  try {
    final u = (await c.getUrl())?.toString() ?? '';
    if (!samePage(u, target)) return false; // اتحوّل لصفحة تسجيل الدخول
    return (await c.evaluateJavascript(source: loggedJs)) == true;
  } catch (_) {
    return false;
  }
}

/// يفتح الصفحة في الخلفية (بنفس تسجيل الدخول المحفوظ) ويقرأ الرصيد.
/// لو sel = null بيدوّر على الرصيد لوحده.
/// onLogin بيقول هل الموقع متسجّل دخول فيه ولا لأ (لو الصفحة فتحت أصلًا)
Future<(double, String, String)?> readBalanceHeadless(String url, String? sel,
    {void Function(bool)? onLogin}) async {
  final done = Completer<(double, String, String)?>();
  var seen = false, logged = false;
  final h = HeadlessInAppWebView(
    initialUrlRequest: URLRequest(url: WebUri(url)),
    initialSettings: webSettings(multi: false),
    onLoadStop: (c, u) async {
      for (var i = 0; i < 6 && !done.isCompleted; i++) {
        await Future.delayed(const Duration(seconds: 2));
        try {
          seen = true;
          if (!await readyToRead(c, url)) continue;
          logged = true;
          final (double, String, String)? r;
          if (balanceLabel(url) != null) {
            r = await detectByLabel(c, url);
          } else if (sel != null) {
            final v = parseAmount((await c.evaluateJavascript(source: readJs(sel)))?.toString());
            r = v == null ? null : (v, sel, url);
          } else {
            r = await detectBalance(c);
          }
          if (r != null && !done.isCompleted) done.complete(r);
        } catch (_) {}
      }
      // آخر محاولة: لو مش متسجّل دخول مانستناش للآخر
      if (!logged && !done.isCompleted) done.complete(null);
    },
  );
  try {
    await h.run();
    return await done.future.timeout(const Duration(seconds: 35), onTimeout: () => null);
  } catch (_) {
    return null;
  } finally {
    if (seen) onLogin?.call(logged);
    await h.dispose();
  }
}

// ================= المتصفح =================
class BTab {
  Key key = UniqueKey();
  int? windowId;
  InAppWebViewController? c;
  String url;
  String title = '';
  double progress = 0;
  late PullToRefreshController ptr = _mkPtr();
  BTab(this.url, {this.windowId});

  PullToRefreshController _mkPtr() => PullToRefreshController(
        settings: PullToRefreshSettings(color: const Color(0xFF16A34A)),
        onRefresh: () => c?.reload(),
      );

  /// يبني صفحة جديدة لنفس الرابط (لما أندرويد يقفل محرك الصفحة)
  void reset() {
    key = UniqueKey();
    windowId = null;
    c = null;
    ptr = _mkPtr();
  }
}

const sessionKey = 'browser_session';

class BrowserPage extends StatefulWidget {
  final Site site;
  final VoidCallback onUpdate;
  final List<String>? restoreTabs; // تبويبات محفوظة لو البرنامج اتقفل وهو فاتح المتصفح
  final int restoreIndex;
  final int initialZoom; // آخر نسبة عرض محفوظة
  const BrowserPage(
      {super.key,
      required this.site,
      required this.onUpdate,
      this.restoreTabs,
      this.restoreIndex = 0,
      this.initialZoom = 75});
  @override
  State<BrowserPage> createState() => _BrowserPageState();
}

class _BrowserPageState extends State<BrowserPage> with WidgetsBindingObserver {
  // بيتحدّث كل ما عنوان أي تبويب يتغيّر (عشان قايمة التبويبات تتحرك معاه)
  final ValueNotifier<int> _titleTick = ValueNotifier(0);
  final tabs = <BTab>[];
  int cur = 0;
  bool picking = false;
  final addr = TextEditingController();
  final addrFocus = FocusNode();
  Timer? _liveTimer;
  bool _liveBusy = false;
  late int zoom = widget.initialZoom.clamp(30, 200); // نسبة عرض المتصفح المحفوظة (الافتراضي 75%)

  BTab get t => tabs[cur];
  Site get site => widget.site;

  @override
  void initState() {
    super.initState();
    final r = widget.restoreTabs?.where((u) => u.startsWith('http')).toList() ?? [];
    if (r.isEmpty) {
      tabs.add(BTab(site.url));
    } else {
      tabs.addAll(r.map(BTab.new));
      cur = widget.restoreIndex.clamp(0, tabs.length - 1);
    }
    addr.text = t.url;
    SharedPreferences.getInstance().then((p) {
      final z = p.getInt(zoomKey);
      if (z != null && z != zoom) {
        zoom = z;
        _syncAll();
      }
    });
    WidgetsBinding.instance.addObserver(this);
    _liveTimer = Timer.periodic(const Duration(seconds: 1), (_) => _liveRead());
  }

  bool _bgBusy = false;
  DateTime _bgNext = DateTime.fromMillisecondsSinceEpoch(0);

  void _applyBalance(double v) {
    if (v == site.amount) return;
    site.amount = v;
    widget.onUpdate();
    _ss(() {});
  }

  /// كل ثانية: رصيد الموقع بيتحدّث لوحده وأنت بتتصفح.
  /// - لو التبويب على صفحة الرصيد: يقرا الرقم الظاهر من غير إعادة تحميل.
  /// - لو على أي صفحة تانية في الموقع: يقرا الرصيد من صفحة الرصيد في الخلفية.
  Future<void> _liveRead() async {
    if (!mounted || picking || site.off || tabs.isEmpty) return;
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
    final wd = balanceSource(site);
    if (wd == null) return;
    final c = t.c;
    if (c != null && samePage(t.url, wd)) {
      if (_liveBusy) return;
      _liveBusy = true;
      try {
        if (!await readyToRead(c, wd)) return;
        double? raw;
        if (balanceLabel(wd) != null) {
          raw = (await detectByLabel(c, wd))?.$1;
        } else if (site.auto) {
          raw = parseAmount((await c.evaluateJavascript(source: readJs(site.selector!)))?.toString());
        }
        final v = raw == null ? null : toUsd(site, raw);
        if (v != null) _applyBalance(v);
      } catch (_) {
      } finally {
        _liveBusy = false;
      }
      return;
    }
    if (_bgBusy || DateTime.now().isBefore(_bgNext)) return;
    _bgBusy = true;
    var ok = false;
    try {
      final r = await readBalanceHeadless(wd, site.auto ? site.selector : null, onLogin: (v) {
        site.logged = v;
        _ss(() {});
      });
      final usd = r == null ? null : toUsd(site, r.$1);
      if (r != null && usd != null && mounted && !site.off) {
        ok = true;
        if (balanceLabel(wd) != null) {
          site.balanceUrl = r.$3;
        } else if (!site.auto) {
          site
            ..selector = r.$2
            ..balanceUrl = r.$3;
        }
        _applyBalance(usd);
      }
    } catch (_) {
    } finally {
      _bgBusy = false;
      _bgNext = DateTime.now().add(Duration(seconds: ok ? 2 : 10));
    }
  }

  /// شريط رصيد الموقع اللي فوق المتصفح
  Widget _balanceBar() => Container(
        width: double.infinity,
        color: const Color(0xFFF0FDF4),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        child: Row(children: [
          const Icon(Icons.account_balance_wallet_rounded, size: 18, color: Color(0xFF15803D)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              site.logged == false ? '${site.name} — سجّل دخول عشان يتقري الرصيد' : 'رصيد ${site.name}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
          Text('\$${fmtBal(site.amount)}',
              textDirection: TextDirection.ltr,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: Color(0xFF15803D))),
        ]),
      );

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) _saveSession();
  }

  /// يحفظ التبويبات المفتوحة علشان لو أندرويد قفل البرنامج في الخلفية يرجع لنفس الصفحات
  Future<void> _saveSession() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(
        sessionKey,
        jsonEncode({
          'site': site.url,
          'tabs': tabs.map((e) => e.url).toList(),
          'cur': cur,
        }));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    SharedPreferences.getInstance().then((p) => p.remove(sessionKey));
    addr.dispose();
    addrFocus.dispose();
    _liveTimer?.cancel();
    _titleTick.dispose();
    super.dispose();
  }

  void _ss(VoidCallback f) {
    if (mounted) setState(f);
  }

  void _msg(String m) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  void _setTitle(BTab tab, String? title) {
    final v = (title ?? '').trim();
    if (v == tab.title) return;
    tab.title = v;
    if (mounted) {
      setState(() {});
      _titleTick.value++;
    }
  }

  void _setUrl(BTab tab, String u) {
    tab.url = u;
    if (tab == t && !addrFocus.hasFocus) addr.text = u;
  }

  /// يبلّغ كل تبويب هل هو الظاهر ولا في الخلفية، وبنسبة العرض
  Future<void> _sync(BTab tab) async {
    final c = tab.c;
    if (c == null) return;
    final a = tabs.isNotEmpty && tab == t, z = zoom / 100;
    try {
      await c.removeUserScriptsByGroupName(groupName: 'bstate');
      await c.addUserScript(userScript: stateScript(a, z));
      await c.evaluateJavascript(source: 'window.__bset&&window.__bset($a,$z);');
    } catch (_) {}
  }

  void _syncAll() {
    for (final tb in List.of(tabs)) {
      _sync(tb);
    }
  }

  Future<void> _setZoom(int z) async {
    zoom = z.clamp(30, 200);
    _syncAll();
    _ss(() {});
    final p = await SharedPreferences.getInstance();
    await p.setInt(zoomKey, zoom);
  }

  void _newTab(String url, {int? windowId}) {
    _ss(() {
      tabs.add(BTab(url, windowId: windowId));
      cur = tabs.length - 1;
      addr.text = url;
    });
    _syncAll();
  }

  void _closeTab(int i) {
    if (i < 0 || i >= tabs.length) return;
    if (tabs.length == 1) {
      Navigator.pop(context);
      return;
    }
    _ss(() {
      tabs.removeAt(i);
      if (cur >= tabs.length || i < cur) cur = (cur - 1).clamp(0, tabs.length - 1);
      addr.text = t.url;
    });
    _syncAll();
  }

  void _switchTab(int i) {
    _ss(() {
      cur = i;
      addr.text = t.url;
    });
    _syncAll();
  }

  Future<void> _autoRead(BTab tab) async {
    // الرصيد يتقري بس من صفحة الرصيد المحددة وبعد تسجيل الدخول
    final wd = balanceSource(site);
    if (site.off || picking || wd == null || !samePage(tab.url, wd)) return;
    Future<bool> ready() async {
      final ok = tab.c != null && await readyToRead(tab.c!, wd);
      if (ok && site.logged != true) {
        site.logged = true; // سجّل دخول: نشيل التنبيه
        widget.onUpdate();
      }
      return ok;
    }
    if (balanceLabel(wd) != null) {
      for (final d in [1500, 4000, 7000]) {
        await Future.delayed(Duration(milliseconds: d));
        if (site.off || tab.c == null) return;
        if (!await ready()) continue;
        final r = await detectByLabel(tab.c!, wd);
        final usd = r == null ? null : toUsd(site, r.$1);
        if (r != null && usd != null) {
          if (usd != site.amount) {
            site
              ..amount = usd
              ..balanceUrl = r.$3;
            widget.onUpdate();
          }
          return;
        }
      }
      return;
    }
    if (!site.auto) {
      for (final d in [2000, 5000]) {
        await Future.delayed(Duration(milliseconds: d));
        if (site.auto || site.off || tab.c == null) return;
        if (!await ready()) continue;
        final r = await detectBalance(tab.c!);
        final usd = r == null ? null : toUsd(site, r.$1);
        if (r != null && usd != null) {
          site
            ..amount = usd
            ..selector = r.$2
            ..balanceUrl = r.$3;
          widget.onUpdate();
          _msg('تم التقاط الرصيد تلقائيًا: \$${fmtBal(usd)}');
          return;
        }
      }
      return;
    }
    final sel = site.selector!;
    for (final d in [1500, 4000]) {
      await Future.delayed(Duration(milliseconds: d));
      try {
        if (!await ready()) continue;
        final raw = parseAmount((await tab.c?.evaluateJavascript(source: readJs(sel)))?.toString());
        final v = raw == null ? null : toUsd(site, raw);
        if (v != null) {
          if (v != site.amount) {
            site.amount = v;
            widget.onUpdate();
          }
          return;
        }
      } catch (_) {}
    }
  }

  Future<void> _startPick() async {
    final wd = balanceSource(site);
    if (wd == null || !samePage(t.url, wd)) {
      _msg('الرصيد بيتحدد من صفحة السحب بس. افتح صفحة السحب الأول'
          '${wd == null ? ' واحفظها من القايمة' : ''}');
      return;
    }
    if (t.c == null || !await readyToRead(t.c!, wd)) {
      _msg('سجّل دخول الأول');
      return;
    }
    _ss(() => picking = true);
    await t.c?.evaluateJavascript(source: pickJs);
  }

  void _cancelPick() {
    t.c?.evaluateJavascript(source: pickOffJs);
    _ss(() => picking = false);
  }

  Future<void> _onPicked(List<dynamic> a) async {
    _ss(() => picking = false);
    final raw = parseAmount(a.length > 1 ? a[1]?.toString() : null);
    if (raw == null) {
      _msg('مفيش رقم في الجزء ده، جرّب تاني واضغط على رقم الرصيد نفسه');
      return;
    }
    final v = toUsd(site, raw);
    if (v == null) {
      _msg('محتاج نت علشان أجيب سعر الروبل، جرّب تاني');
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('قراءة الرصيد'),
        content: Text(site.currency == 'RUB'
            ? 'الرصيد اللي اتقرا: ${fmtBal(raw)} ₽ = \$${fmtBal(v)}\nأحفظه وأقراه تلقائيًا بعد كده؟'
            : 'الرصيد اللي اتقرا: \$${fmtBal(v)}\nأحفظه وأقراه تلقائيًا بعد كده؟'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('لا')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('حفظ')),
        ],
      ),
    );
    if (ok != true) return;
    site
      ..selector = a[0].toString()
      ..balanceUrl = a[2].toString()
      ..amount = v;
    widget.onUpdate();
    _msg('تمام، الرصيد هيتحدث تلقائيًا');
  }

  /// تيك توك وإنستجرام يفتحوا في برامجهم (true = اتفتح في البرنامج)
  // ===== نوافذ الجافاسكريبت المنبثقة: alert / confirm / prompt =====
  Future<bool?> _jsDialog(String msg, {bool cancelable = false}) {
    if (!mounted) return Future.value(null);
    return showDialog<bool>(
      context: context,
      barrierDismissible: cancelable,
      builder: (c) => AlertDialog(
        content: SingleChildScrollView(child: Text(msg)),
        actions: [
          if (cancelable) TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('موافق')),
        ],
      ),
    );
  }

  Future<String?> _jsPrompt(String msg, String def) {
    if (!mounted) return Future.value(null);
    final ctl = TextEditingController(text: def);
    return showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(msg),
        content: TextField(controller: ctl, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('إلغاء')),
          TextButton(onPressed: () => Navigator.pop(c, ctl.text), child: const Text('موافق')),
        ],
      ),
    );
  }

  Future<bool> _openInApp(Uri? u) async {
    if (u == null || !u.scheme.startsWith('http')) return false;
    final h = u.host.toLowerCase();
    bool on(String d) => h == d || h.endsWith('.$d');
    if (!(on('tiktok.com') || on('instagram.com') || on('instagr.am'))) return false;
    try {
      return await launchUrl(u, mode: LaunchMode.externalNonBrowserApplication);
    } catch (_) {
      return false; // البرنامج مش متسطب: تفتح في المتصفح عادي
    }
  }

  Future<NavigationActionPolicy> _override(
      InAppWebViewController c, NavigationAction nav) async {
    final u = nav.request.url;
    if (nav.isForMainFrame && await _openInApp(u)) return NavigationActionPolicy.CANCEL;
    const ok = ['http', 'https', 'about', 'data', 'javascript', 'blob', 'file'];
    if (u == null || ok.contains(u.scheme)) return NavigationActionPolicy.ALLOW;
    final s = u.toString();
    try {
      if (await launchUrl(Uri.parse(s), mode: LaunchMode.externalApplication)) {
        return NavigationActionPolicy.CANCEL;
      }
    } catch (_) {}
    final fb = RegExp(r'S\.browser_fallback_url=([^;]+)').firstMatch(s);
    if (fb != null) {
      c.loadUrl(urlRequest: URLRequest(url: WebUri(Uri.decodeComponent(fb.group(1)!))));
    }
    return NavigationActionPolicy.CANCEL;
  }

  Future<void> _longPress(InAppWebViewController c, InAppWebViewHitTestResult hit) async {
    String? link, img;
    if (hit.type == InAppWebViewHitTestResultType.SRC_ANCHOR_TYPE) {
      link = hit.extra;
    } else if (hit.type == InAppWebViewHitTestResultType.SRC_IMAGE_ANCHOR_TYPE) {
      img = hit.extra;
      link = (await c.requestFocusNodeHref())?.url?.toString();
    } else if (hit.type == InAppWebViewHitTestResultType.IMAGE_TYPE) {
      img = hit.extra;
    } else {
      return;
    }
    if (!mounted) return;
    void copy(String v) {
      Clipboard.setData(ClipboardData(text: v));
      _msg('تم النسخ');
    }

    showModalBottomSheet(
      context: context,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(link ?? img ?? '',
                maxLines: 2, overflow: TextOverflow.ellipsis, textDirection: TextDirection.ltr,
                style: const TextStyle(color: Colors.grey)),
          ),
          if (link != null) ...[
            ListTile(
              leading: const Icon(Icons.tab),
              title: const Text('فتح في تبويب جديد'),
              onTap: () async {
                Navigator.pop(c);
                if (!await _openInApp(Uri.tryParse(link!))) _newTab(link!);
              },
            ),
            ListTile(
              leading: const Icon(Icons.copy),
              title: const Text('نسخ الرابط'),
              onTap: () {
                Navigator.pop(c);
                copy(link!);
              },
            ),
            ListTile(
              leading: const Icon(Icons.open_in_new),
              title: const Text('فتح في متصفح خارجي'),
              onTap: () {
                Navigator.pop(c);
                launchUrl(Uri.parse(link!), mode: LaunchMode.externalApplication);
              },
            ),
          ],
          if (img != null) ...[
            ListTile(
              leading: const Icon(Icons.image),
              title: const Text('فتح الصورة في تبويب جديد'),
              onTap: () {
                Navigator.pop(c);
                _newTab(img!);
              },
            ),
            ListTile(
              leading: const Icon(Icons.link),
              title: const Text('نسخ رابط الصورة'),
              onTap: () {
                Navigator.pop(c);
                copy(img!);
              },
            ),
          ],
        ]),
      ),
    );
  }

  void _showTabs() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (c) => ValueListenableBuilder<int>(
        valueListenable: _titleTick,
        builder: (c, _, __) => StatefulBuilder(
        builder: (c, ss) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.7),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              ListTile(
                title: Text('التبويبات (${tabs.length})',
                    style: const TextStyle(fontWeight: FontWeight.bold)),
                trailing: FilledButton.icon(
                  icon: const Icon(Icons.add),
                  label: const Text('تبويب جديد'),
                  onPressed: () {
                    Navigator.pop(c);
                    _newTab('https://www.google.com');
                  },
                ),
              ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: tabs.length,
                  itemBuilder: (_, i) {
                    final tb = tabs[i];
                    return ListTile(
                      selected: i == cur,
                      leading: Image.network(
                        'https://www.google.com/s2/favicons?sz=64&domain=${Uri.tryParse(tb.url)?.host ?? ''}',
                        width: 24,
                        height: 24,
                        errorBuilder: (_, __, ___) => const Icon(Icons.public),
                      ),
                      title: Text(tb.title.isEmpty ? tb.url : tb.title,
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(tb.url,
                          maxLines: 1, overflow: TextOverflow.ellipsis, textDirection: TextDirection.ltr),
                      trailing: IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () {
                          if (tabs.length == 1) Navigator.pop(c);
                          _closeTab(i);
                          ss(() {});
                        },
                      ),
                      onTap: () {
                        Navigator.pop(c);
                        _switchTab(i);
                      },
                    );
                  },
                ),
              ),
            ]),
          ),
        ),
        ),
      ),
    );
  }

  Future<void> _menu(String v) async {
    switch (v) {
      case 'zoom':
        break;
      case 'fwd':
        t.c?.goForward();
      case 'reload':
        t.c?.reload();
      case 'new':
        _newTab('https://www.google.com');
      case 'copy':
        Clipboard.setData(ClipboardData(text: t.url));
        _msg('تم نسخ الرابط');
      case 'ext':
        launchUrl(Uri.parse(t.url), mode: LaunchMode.externalApplication);
      case 'pick':
        _startPick();
      case 'noauto':
        site
          ..selector = ''
          ..balanceUrl = null;
        widget.onUpdate();
        _msg('تم إيقاف القراءة التلقائية');
      case 'wd':
        site.withdraw = t.url;
        if (!site.off) site.selector = null; // يدوّر على الرصيد في الصفحة الجديدة
        widget.onUpdate();
        _msg('تم حفظ الصفحة دي كصفحة السحب');
      case 'autoon':
        site.selector = null;
        widget.onUpdate();
        _autoRead(t);
    }
  }

  Widget _web(BTab tab) => InAppWebView(
        key: tab.key,
        windowId: tab.windowId,
        initialUrlRequest: tab.windowId == null ? URLRequest(url: WebUri(tab.url)) : null,
        initialSettings: webSettings(),
        initialUserScripts: UnmodifiableListView([visScript, pinchScript, stateScript(tab == t, zoom / 100)]),
        pullToRefreshController: tab.ptr,
        onWebViewCreated: (c) {
          tab.c = c;
          _sync(tab);
          c.addJavaScriptHandler(
              handlerName: 'titleChanged',
              callback: (a) {
                _setTitle(tab, a.isNotEmpty ? a[0]?.toString() : null);
                return null;
              });
          c.addJavaScriptHandler(
              handlerName: 'zoomChanged',
              callback: (a) {
                final v = a.isNotEmpty && a[0] is num ? (a[0] as num).toDouble() : 0.0;
                if (v > 0) {
                  final z = (v * 100).round().clamp(30, 200);
                  if ((z - zoom).abs() >= 2) _setZoom(z);
                }
                return null;
              });
          c.addJavaScriptHandler(
              handlerName: 'pickBalance',
              callback: (a) {
                _onPicked(a);
                return null;
              });
        },
        onLoadStart: (c, u) {
          if (u != null) _ss(() => _setUrl(tab, u.toString()));
        },
        onLoadStop: (c, u) {
          tab.ptr.endRefreshing();
          c.evaluateJavascript(source: titleWatchJs);
          c.evaluateJavascript(source: 'window.__bset&&window.__bset(${tab == t},${zoom / 100});');
          _autoRead(tab);
        },
        onUpdateVisitedHistory: (c, u, _) {
          if (u != null) _ss(() => _setUrl(tab, u.toString()));
        },
        onProgressChanged: (c, p) {
          if (p == 100) tab.ptr.endRefreshing();
          _ss(() => tab.progress = p / 100);
        },
        onTitleChanged: (c, title) => _setTitle(tab, title),
        shouldOverrideUrlLoading: _override,
        onCreateWindow: (c, a) async {
          if (await _openInApp(a.request.url)) return false;
          _newTab(a.request.url?.toString() ?? '', windowId: a.windowId);
          return true;
        },
        onCloseWindow: (c) => _closeTab(tabs.indexOf(tab)),
        onJsAlert: (c, r) async {
          await _jsDialog(r.message ?? '');
          return JsAlertResponse(handledByClient: true, action: JsAlertResponseAction.CONFIRM);
        },
        onJsConfirm: (c, r) async {
          final ok = await _jsDialog(r.message ?? '', cancelable: true) ?? false;
          return JsConfirmResponse(
              handledByClient: true,
              action: ok ? JsConfirmResponseAction.CONFIRM : JsConfirmResponseAction.CANCEL);
        },
        onJsPrompt: (c, r) async {
          final v = await _jsPrompt(r.message ?? '', r.defaultValue ?? '');
          return JsPromptResponse(
              handledByClient: true,
              value: v,
              action: v == null ? JsPromptResponseAction.CANCEL : JsPromptResponseAction.CONFIRM);
        },
        onJsBeforeUnload: (c, r) async => JsBeforeUnloadResponse(
            handledByClient: true, action: JsBeforeUnloadResponseAction.CONFIRM),
        onLongPressHitTestResult: _longPress,
        onRenderProcessGone: (c, d) => _ss(tab.reset),
        onDownloadStartRequest: (c, r) =>
            launchUrl(r.url, mode: LaunchMode.externalApplication),
        onPermissionRequest: (c, r) async => PermissionResponse(
            resources: r.resources, action: PermissionResponseAction.GRANT),
      );

  /// صف التكبير والتصغير جوّه قايمة المتصفح (القايمة ماتقفلش وانت بتغيّر)
  Widget _zoomRow() => StatefulBuilder(
        builder: (c, ss) => Row(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.zoom_in, size: 20),
          const SizedBox(width: 6),
          const Text('العرض'),
          const SizedBox(width: 4),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.remove_circle_outline),
            onPressed: zoom <= 30 ? null : () => _setZoom(zoom - 5).then((_) => ss(() {})),
          ),
          InkWell(
            onTap: () => _setZoom(75).then((_) => ss(() {})),
            child: SizedBox(
              width: 44,
              child: Text('$zoom%',
                  textAlign: TextAlign.center,
                  textDirection: TextDirection.ltr,
                  style: const TextStyle(fontWeight: FontWeight.bold)),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.add_circle_outline),
            onPressed: zoom >= 200 ? null : () => _setZoom(zoom + 5).then((_) => ss(() {})),
          ),
        ]),
      );

  Future<void> _back() async {
    if (picking) return _cancelPick();
    if (await t.c?.canGoBack() ?? false) {
      t.c!.goBack();
    } else if (tabs.length > 1) {
      _closeTab(cur);
    } else if (mounted) {
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        appBar: AppBar(
          titleSpacing: 0,
          leading: IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
          // اسم الصفحة بس، من غير خانة كتابة العنوان
          title: Row(children: [
            Icon(t.url.startsWith('https') ? Icons.lock : Icons.public, size: 16),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                t.title.isNotEmpty ? t.title : (Uri.tryParse(t.url)?.host ?? ''),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
              ),
            ),
          ]),
          actions: [
            InkWell(
              onTap: _showTabs,
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 6),
                width: 26,
                height: 26,
                alignment: Alignment.center,
                decoration: BoxDecoration(border: Border.all(width: 2), borderRadius: BorderRadius.circular(6)),
                child: Text('${tabs.length}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
              ),
            ),
            PopupMenuButton<String>(
              onSelected: _menu,
              itemBuilder: (_) => [
                PopupMenuItem(value: 'zoom', child: _zoomRow()),
                const PopupMenuDivider(),
                const PopupMenuItem(value: 'fwd', child: Text('للأمام')),
                const PopupMenuItem(value: 'reload', child: Text('إعادة تحميل')),
                const PopupMenuItem(value: 'new', child: Text('تبويب جديد')),
                const PopupMenuItem(value: 'copy', child: Text('نسخ الرابط')),
                const PopupMenuItem(value: 'ext', child: Text('فتح في متصفح خارجي')),
                if (!site.isDefault) ...[
                  const PopupMenuItem(value: 'pick', child: Text('تحديد الرصيد من الصفحة')),
                  const PopupMenuItem(value: 'wd', child: Text('حفظ الصفحة دي كصفحة السحب')),
                ],
                if (site.auto && !site.isDefault)
                  const PopupMenuItem(value: 'noauto', child: Text('إيقاف قراءة الرصيد التلقائية')),
                if (site.off)
                  const PopupMenuItem(value: 'autoon', child: Text('تشغيل قراءة الرصيد التلقائية')),
              ],
            ),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(3),
            child: t.progress < 1
                ? LinearProgressIndicator(value: t.progress, minHeight: 3)
                : const SizedBox(height: 3),
          ),
        ),
        body: Column(children: [
          _balanceBar(),
          if (picking)
            Container(
              width: double.infinity,
              color: const Color(0xFFFEF9C3),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Row(children: [
                const Expanded(child: Text('اضغط على رقم الرصيد في الصفحة')),
                TextButton(onPressed: _cancelPick, child: const Text('إلغاء')),
              ]),
            ),
          // كل التبويبات شغالة فعلًا (مش متوقفة) والظاهر فوقهم، علشان عدّاد الإعلان
          // في التبويب اللي ورا يكمّل عدّ لحد الآخر
          Expanded(
            child: Stack(fit: StackFit.expand, children: [
              for (final tb in [...tabs.where((x) => x != t), t])
                KeyedSubtree(
                  key: ObjectKey(tb),
                  child: IgnorePointer(
                    ignoring: tb != t,
                    child: ExcludeFocus(excluding: tb != t, child: _web(tb)),
                  ),
                ),
            ]),
          ),
        ]),
      ),
    );
  }
}
