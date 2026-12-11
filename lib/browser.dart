import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:url_launcher/url_launcher.dart';

import 'main.dart';

const chromeUA =
    'Mozilla/5.0 (Linux; Android 14; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

InAppWebViewSettings webSettings({bool multi = true}) => InAppWebViewSettings(
      userAgent: chromeUA,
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

const pickOffJs = 'if(window.__pkoff)window.__pkoff();';

String readJs(String sel) =>
    '(function(){var e=document.querySelector(${jsonEncode(sel)});return e?(e.innerText||e.textContent||"").trim():null;})()';

String baseHost(String url) => (Uri.tryParse(url)?.host ?? '').replaceFirst('www.', '');

/// يفتح صفحة الرصيد في الخلفية (بنفس تسجيل الدخول المحفوظ) ويقرأ الرقم.
Future<double?> readBalanceHeadless(String url, String sel) async {
  final done = Completer<double?>();
  final h = HeadlessInAppWebView(
    initialUrlRequest: URLRequest(url: WebUri(url)),
    initialSettings: webSettings(multi: false),
    onLoadStop: (c, u) async {
      for (var i = 0; i < 6 && !done.isCompleted; i++) {
        await Future.delayed(const Duration(seconds: 2));
        try {
          final v = parseAmount((await c.evaluateJavascript(source: readJs(sel)))?.toString());
          if (v != null && !done.isCompleted) done.complete(v);
        } catch (_) {}
      }
    },
  );
  try {
    await h.run();
    return await done.future.timeout(const Duration(seconds: 35), onTimeout: () => null);
  } catch (_) {
    return null;
  } finally {
    await h.dispose();
  }
}

// ================= المتصفح =================
class BTab {
  final Key key = UniqueKey();
  final int? windowId;
  InAppWebViewController? c;
  String url;
  String title = '';
  double progress = 0;
  late final PullToRefreshController ptr = PullToRefreshController(
    settings: PullToRefreshSettings(color: const Color(0xFF16A34A)),
    onRefresh: () => c?.reload(),
  );
  BTab(this.url, {this.windowId});
}

class BrowserPage extends StatefulWidget {
  final Site site;
  final VoidCallback onUpdate;
  const BrowserPage({super.key, required this.site, required this.onUpdate});
  @override
  State<BrowserPage> createState() => _BrowserPageState();
}

class _BrowserPageState extends State<BrowserPage> {
  final tabs = <BTab>[];
  int cur = 0;
  bool picking = false;
  final addr = TextEditingController();
  final addrFocus = FocusNode();

  BTab get t => tabs[cur];
  Site get site => widget.site;

  @override
  void initState() {
    super.initState();
    tabs.add(BTab(site.url));
    addr.text = site.url;
  }

  @override
  void dispose() {
    addr.dispose();
    addrFocus.dispose();
    super.dispose();
  }

  void _ss(VoidCallback f) {
    if (mounted) setState(f);
  }

  void _msg(String m) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  void _setUrl(BTab tab, String u) {
    tab.url = u;
    if (tab == t && !addrFocus.hasFocus) addr.text = u;
  }

  void _go(String v) {
    v = v.trim();
    if (v.isEmpty) return;
    final isUrl = v.contains('.') && !v.contains(' ');
    final url = isUrl ? normalizeUrl(v) : 'https://www.google.com/search?q=${Uri.encodeQueryComponent(v)}';
    t.c?.loadUrl(urlRequest: URLRequest(url: WebUri(url)));
    addrFocus.unfocus();
  }

  void _newTab(String url, {int? windowId}) => _ss(() {
        tabs.add(BTab(url, windowId: windowId));
        cur = tabs.length - 1;
        addr.text = url;
      });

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
  }

  void _switchTab(int i) => _ss(() {
        cur = i;
        addr.text = t.url;
      });

  Future<void> _autoRead(BTab tab) async {
    final sel = site.selector;
    if (sel == null || picking || baseHost(tab.url) != baseHost(site.url)) return;
    for (final d in [1500, 4000]) {
      await Future.delayed(Duration(milliseconds: d));
      try {
        final v = parseAmount((await tab.c?.evaluateJavascript(source: readJs(sel)))?.toString());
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
    _ss(() => picking = true);
    await t.c?.evaluateJavascript(source: pickJs);
  }

  void _cancelPick() {
    t.c?.evaluateJavascript(source: pickOffJs);
    _ss(() => picking = false);
  }

  Future<void> _onPicked(List<dynamic> a) async {
    _ss(() => picking = false);
    final v = parseAmount(a.length > 1 ? a[1]?.toString() : null);
    if (v == null) {
      _msg('مفيش رقم في الجزء ده، جرّب تاني واضغط على رقم الرصيد نفسه');
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('قراءة الرصيد'),
        content: Text('الرصيد اللي اتقرا: ${fmt(v)}\nأحفظه وأقراه تلقائيًا بعد كده؟'),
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

  Future<NavigationActionPolicy> _override(
      InAppWebViewController c, NavigationAction nav) async {
    final u = nav.request.url;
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
              onTap: () {
                Navigator.pop(c);
                _newTab(link!);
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
      builder: (c) => StatefulBuilder(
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
    );
  }

  Future<void> _menu(String v) async {
    switch (v) {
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
          ..selector = null
          ..balanceUrl = null;
        widget.onUpdate();
        _msg('تم إيقاف القراءة التلقائية');
    }
  }

  Widget _web(BTab tab) => InAppWebView(
        key: tab.key,
        windowId: tab.windowId,
        initialUrlRequest: tab.windowId == null ? URLRequest(url: WebUri(tab.url)) : null,
        initialSettings: webSettings(),
        pullToRefreshController: tab.ptr,
        onWebViewCreated: (c) {
          tab.c = c;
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
          _autoRead(tab);
        },
        onUpdateVisitedHistory: (c, u, _) {
          if (u != null) _ss(() => _setUrl(tab, u.toString()));
        },
        onProgressChanged: (c, p) {
          if (p == 100) tab.ptr.endRefreshing();
          _ss(() => tab.progress = p / 100);
        },
        onTitleChanged: (c, title) => _ss(() => tab.title = title ?? ''),
        shouldOverrideUrlLoading: _override,
        onCreateWindow: (c, a) async {
          _newTab(a.request.url?.toString() ?? '', windowId: a.windowId);
          return true;
        },
        onCloseWindow: (c) => _closeTab(tabs.indexOf(tab)),
        onLongPressHitTestResult: _longPress,
        onDownloadStartRequest: (c, r) =>
            launchUrl(r.url, mode: LaunchMode.externalApplication),
        onPermissionRequest: (c, r) async => PermissionResponse(
            resources: r.resources, action: PermissionResponseAction.GRANT),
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
          title: TextField(
            controller: addr,
            focusNode: addrFocus,
            textDirection: TextDirection.ltr,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.go,
            onSubmitted: _go,
            onTap: () => addr.selection = TextSelection(baseOffset: 0, extentOffset: addr.text.length),
            style: const TextStyle(fontSize: 14),
            decoration: InputDecoration(
              isDense: true,
              filled: true,
              fillColor: Colors.black.withOpacity(0.05),
              prefixIcon: Icon(t.url.startsWith('https') ? Icons.lock : Icons.public, size: 18),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: BorderSide.none),
            ),
          ),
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
                const PopupMenuItem(value: 'fwd', child: Text('للأمام')),
                const PopupMenuItem(value: 'reload', child: Text('إعادة تحميل')),
                const PopupMenuItem(value: 'new', child: Text('تبويب جديد')),
                const PopupMenuItem(value: 'copy', child: Text('نسخ الرابط')),
                const PopupMenuItem(value: 'ext', child: Text('فتح في متصفح خارجي')),
                const PopupMenuItem(value: 'pick', child: Text('تحديد الرصيد من الصفحة')),
                if (site.selector != null)
                  const PopupMenuItem(value: 'noauto', child: Text('إيقاف قراءة الرصيد التلقائية')),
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
          Expanded(child: IndexedStack(index: cur, children: tabs.map(_web).toList())),
        ]),
      ),
    );
  }
}
