<?php

declare(strict_types=1);

/**
 * The in-app theme reaches Android through `System.SetAppearance` (resources/js/app.js),
 * so the status bar icons follow the theme instead of the system night mode.
 *
 * Off-device there is no bridge, so the page's `fetch` to `/_native/api/call` is answered
 * by an init script that records the body and replies like the bridge would. The script
 * also raises NativePHP's POST-shim flag, which the device sets in `onPageFinished`.
 *
 * The first case is the one that was broken on the emulator on 2026-11-30: `@fluxAppearance`
 * puts a plain `window.Flux` object in place before Alpine, the effect watched that object
 * and no call was ever sent.
 */
const NATIVE_BRIDGE_FAKE = <<<'JS'
    window.__nphpPostPatched = true;
    window.__bridgeCalls = [];
    const originalFetch = window.fetch.bind(window);
    window.fetch = (input, init) => {
        const url = typeof input === 'string' ? input : input.url;
        if (url.includes('/_native/api/call')) {
            window.__bridgeCalls.push(JSON.parse(init.body));
            return Promise.resolve(new Response('{"status":"success","data":{"success":true}}', {
                status: 200,
                headers: { 'Content-Type': 'application/json' },
            }));
        }
        return originalFetch(input, init);
    };
JS;

function openWithBridgeFake(bool $inApp): object
{
    config(['nativephp-internal.running' => $inApp]);

    $page = visit('/start')->on()->mobile()->inDarkMode();
    $page->page()->context()->addInitScript(NATIVE_BRIDGE_FAKE);
    $page->script('() => localStorage.removeItem("companion.native-appearance")');
    $page->page()->reload();
    $page->page()->waitForLoadState('networkidle');

    return $page;
}

/** @return list<array{method: string, params: array{mode: string}}> */
function bridgeCalls(object $page, int $expected): array
{
    for ($i = 0; $i < 25 && count($page->script('() => window.__bridgeCalls')) < $expected; $i++) {
        usleep(100_000);
    }
    usleep(300_000);

    return $page->script('() => window.__bridgeCalls');
}

it('hands the theme to the native shell on start and on every switch', function () {
    $page = openWithBridgeFake(inApp: true);

    expect(bridgeCalls($page, 1))->toBe([
        ['method' => 'System.SetAppearance', 'params' => ['mode' => 'dark']],
    ]);

    $page->script('() => { window.Flux.appearance = "light"; }');

    expect(bridgeCalls($page, 2))->toBe([
        ['method' => 'System.SetAppearance', 'params' => ['mode' => 'dark']],
        ['method' => 'System.SetAppearance', 'params' => ['mode' => 'light']],
    ]);
});

it('sends nothing on a page load whose theme the shell already has', function () {
    $page = openWithBridgeFake(inApp: true);
    bridgeCalls($page, 1);

    $page->page()->reload();
    $page->page()->waitForLoadState('networkidle');

    expect(bridgeCalls($page, 1))->toBe([]);
});

it('never calls the bridge outside the app shell', function () {
    $page = openWithBridgeFake(inApp: false);

    expect($page->script('() => window.__nostrMobile'))->toBeFalse()
        ->and(bridgeCalls($page, 1))->toBe([]);
});
