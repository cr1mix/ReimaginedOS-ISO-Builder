using System;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Controls;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.Wpf;

namespace ReimaginedOS.IsoBuilder
{
    public sealed class FileReplacedException : Exception { }

    public sealed class MicrosoftPage : IDisposable
    {
        private const string Address = "https://www.microsoft.com/en-us/software-download/windows11";
        private readonly TaskCompletionSource<string> _link = new TaskCompletionSource<string>();
        private readonly Action<string> _askUser;
        private readonly Panel _host;
        private readonly WebView2 _web = new WebView2();
        private string _expected;
        private ulong _first;

        public MicrosoftPage(Panel host, Action<string> askUser)
        {
            _host = host;
            _askUser = askUser;
            _host.Children.Add(_web);
        }

        public async Task<string> GetLinkAsync(string expected, CancellationToken cancel)
        {
            _expected = expected;
            using (cancel.Register(() => _link.TrySetCanceled()))
            {
                try
                {
                    var environment = await CoreWebView2Environment.CreateAsync(null, Path.Combine(Session.DataFolder, "web"), new CoreWebView2EnvironmentOptions { Language = "en-US" });
                    await _web.EnsureCoreWebView2Async(environment);
                }
                catch (WebView2RuntimeNotFoundException)
                {
                    throw new InvalidOperationException("This PC doesn't have Microsoft Edge WebView2, which opens Microsoft's page. Pick another version, or download the ISO in your browser and choose My own ISO.");
                }
                var core = _web.CoreWebView2;
                core.Settings.AreDevToolsEnabled = false;
                core.NewWindowRequested += (s, e) => e.Handled = true;
                core.NavigationStarting += (s, e) => { if (_first == 0) _first = e.NavigationId; e.Cancel = !IsMicrosoft(e.Uri); };
                core.NavigationCompleted += (s, e) => { if (!e.IsSuccess && e.NavigationId == _first) _link.TrySetException(new IOException("Microsoft's page didn't open. Check your internet connection.")); };
                core.WebMessageReceived += (s, e) => Heard(e.TryGetWebMessageAsString());
                core.DOMContentLoaded += async (s, e) => await core.ExecuteScriptAsync(Script);
                core.DownloadStarting += Offered;
                core.Navigate(Address);
                return await _link.Task;
            }
        }

        private void Heard(string message)
        {
            if (message.StartsWith("blocked|")) _link.TrySetException(new IOException("Microsoft's page refused the download on this connection."));
            else if (message.StartsWith("stuck|")) _askUser("The page didn't let me click through it.");
        }

        private void Offered(object sender, CoreWebView2DownloadStartingEventArgs e)
        {
            e.Handled = true;
            e.Cancel = true;
            var address = e.DownloadOperation.Uri;
            if (!IsMicrosoft(address)) return;
            var name = Path.GetFileName(new Uri(address).LocalPath);
            if (name == _expected) _link.TrySetResult(address);
            else _link.TrySetException(new FileReplacedException());
        }

        private static bool IsMicrosoft(string address) =>
            Uri.TryCreate(address, UriKind.Absolute, out var uri) && uri.Scheme == "https" && (uri.Host == "microsoft.com" || uri.Host.EndsWith(".microsoft.com"));

        public void Dispose()
        {
            _host.Children.Clear();
            _web.Dispose();
        }

        private const string Script = @"
(() => {
  if (window.__ros) return; window.__ros = true;
  const say = (state, text) => window.chrome.webview.postMessage(state + '|' + (text || ''));
  const shown = e => !!e && e.getClientRects().length > 0;
  const pick = (box, test) => {
    const option = [...box.options].find(o => test(o.textContent.trim()));
    if (!option) return false;
    box.value = option.value;
    box.dispatchEvent(new Event('change', { bubbles: true }));
    return true;
  };
  let state = 'edition', since = Date.now();
  const go = next => { state = next; since = Date.now(); say(next); };
  say('edition');
  const timer = setInterval(() => {
    const problem = document.getElementById('errorModalMessage');
    if (shown(problem) && problem.textContent.trim()) { clearInterval(timer); say('blocked', problem.textContent.trim()); return; }
    if (Date.now() - since > 45000) { clearInterval(timer); say('stuck', state); return; }
    if (state === 'edition') {
      const box = document.getElementById('product-edition'), button = document.getElementById('submit-product-edition');
      if (shown(box) && button && pick(box, t => /^Windows 11 .*x64/i.test(t))) { button.click(); go('language'); }
    } else if (state === 'language') {
      const box = document.getElementById('product-languages'), button = document.getElementById('submit-sku');
      if (shown(box) && button && pick(box, t => t === 'English (United States)')) { button.click(); go('link'); }
    } else if (state === 'link') {
      const link = [...document.querySelectorAll('#download-links a, a[href*="".iso""]')].find(a => shown(a) && /\.iso/i.test(a.href));
      if (link) { clearInterval(timer); say('download', link.href.split('?')[0]); link.click(); }
    }
  }, 700);
})();";
    }
}
