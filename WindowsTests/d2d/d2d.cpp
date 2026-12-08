// Regression test for Direct2D gaps that left Microsoft 365 Excel's window blank or black (#93; scripts/patches/
// wine/0025 to 0028). C++ because the Direct2D headers are; linked statically so the bottle needs no runtime DLL.
// The check that crashes without its patch comes last, so the others still report. Exit 0 = all pass.
#include <initguid.h>
#include <windows.h>
#include <wincodec.h>
#include <d3d11.h>
#include <d2d1_1.h>
#include <d2d1effects.h>
#include <d2d1effectauthor.h>
#include <stdio.h>
#include <stdlib.h>

static int failed;

static void check(bool ok, const char *what, const char *detail)
{
    if (ok) printf("PASS: %s\n", what);
    else { printf("FAIL: %s: %s\n", what, detail); failed = 1; }
    fflush(stdout);
}

// An effect of the program's own whose graph is one node that is not a draw transform, as Office registers them.
// {3f6a1b52-9c1e-4d0b-8a57-484152424f52}
DEFINE_GUID(CLSID_OffsetOnly, 0x3f6a1b52, 0x9c1e, 0x4d0b, 0x8a, 0x57, 0x48, 0x41, 0x52, 0x42, 0x4f, 0x52);

struct OffsetOnly final : ID2D1EffectImpl
{
    LONG refs = 1;
    STDMETHODIMP QueryInterface(REFIID iid, void **out) override
    {
        if (iid == IID_IUnknown || iid == IID_ID2D1EffectImpl) { *out = this; AddRef(); return S_OK; }
        *out = nullptr; return E_NOINTERFACE;
    }
    STDMETHODIMP_(ULONG) AddRef() override { return InterlockedIncrement(&refs); }
    STDMETHODIMP_(ULONG) Release() override { LONG r = InterlockedDecrement(&refs); if (!r) delete this; return r; }
    STDMETHODIMP Initialize(ID2D1EffectContext *context, ID2D1TransformGraph *graph) noexcept override
    {
        ID2D1OffsetTransform *offset;
        HRESULT hr = context->CreateOffsetTransform(D2D1::Point2L(0, 0), &offset);
        if (FAILED(hr)) return hr;
        hr = graph->SetSingleTransformNode(offset);
        offset->Release();
        return hr;
    }
    STDMETHODIMP PrepareForRender(D2D1_CHANGE_TYPE) noexcept override { return S_OK; }
    STDMETHODIMP SetGraph(ID2D1TransformGraph *) noexcept override { return E_NOTIMPL; }
    static HRESULT __stdcall create(IUnknown **out) { *out = new OffsetOnly; return S_OK; }
};

// 0056: device contexts made one after another on one device, as Office makes one for every frame it draws (#119).
// Each has to draw, and those after the first must not pay again for what the first one set up: before the patch
// every context had shaders of its own, which the renderer compiled and linked anew when the context first drew
// (18 ms a context against 0.6 ms).
static void contexts_on_one_device(ID2D1Factory1 *factory)
{
    enum { contexts = 30 };
    char detail[128];
    D3D_FEATURE_LEVEL level = D3D_FEATURE_LEVEL_10_0;
    ID3D11Device *d3d = nullptr;
    ID3D11DeviceContext *d3d_context = nullptr;
    IDXGIDevice *dxgi = nullptr;
    IDXGISurface *surface = nullptr;
    ID3D11Texture2D *target = nullptr, *staging = nullptr;
    ID2D1Device *device = nullptr;
    D3D11_TEXTURE2D_DESC desc = {};
    double ms[contexts];
    LARGE_INTEGER frequency, start, end;
    bool drawn = true;

    HRESULT hr = D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT, &level, 1,
                                   D3D11_SDK_VERSION, &d3d, nullptr, &d3d_context);
    if (SUCCEEDED(hr)) hr = d3d->QueryInterface(IID_IDXGIDevice, (void **)&dxgi);
    if (SUCCEEDED(hr)) hr = factory->CreateDevice(dxgi, &device);
    desc.Width = desc.Height = 256;
    desc.MipLevels = desc.ArraySize = 1;
    desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    desc.SampleDesc.Count = 1;
    desc.BindFlags = D3D11_BIND_RENDER_TARGET;
    if (SUCCEEDED(hr)) hr = d3d->CreateTexture2D(&desc, nullptr, &target);
    if (SUCCEEDED(hr)) hr = target->QueryInterface(IID_IDXGISurface, (void **)&surface);
    desc.Width = desc.Height = 1;
    desc.Usage = D3D11_USAGE_STAGING;
    desc.BindFlags = 0;
    desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    if (SUCCEEDED(hr)) hr = d3d->CreateTexture2D(&desc, nullptr, &staging);

    QueryPerformanceFrequency(&frequency);
    for (int i = 0; SUCCEEDED(hr) && i < contexts; ++i)
    {
        // A colour of its own for each context, so a frame left from the one before can't pass for this one's.
        D2D1_COLOR_F colour = D2D1::ColorF(0.0f, (i & 1) ? 1.0f : 0.0f, (i & 1) ? 0.0f : 1.0f);
        D2D1_BITMAP_PROPERTIES1 props = D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_TARGET | D2D1_BITMAP_OPTIONS_CANNOT_DRAW,
                D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED));
        D3D11_BOX box = {128, 128, 0, 129, 129, 1};
        D3D11_MAPPED_SUBRESOURCE map;
        ID2D1SolidColorBrush *brush = nullptr;
        ID2D1DeviceContext *context = nullptr;
        ID2D1Bitmap1 *bitmap = nullptr;

        QueryPerformanceCounter(&start);
        hr = device->CreateDeviceContext(D2D1_DEVICE_CONTEXT_OPTIONS_NONE, &context);
        if (SUCCEEDED(hr)) hr = context->CreateBitmapFromDxgiSurface(surface, &props, &bitmap);
        if (SUCCEEDED(hr))
        {
            context->SetTarget(bitmap);
            context->BeginDraw();
            context->Clear(D2D1::ColorF(D2D1::ColorF::Black));
            if (SUCCEEDED(context->CreateSolidColorBrush(colour, &brush)))
            {
                context->FillRectangle(D2D1::RectF(64.0f, 64.0f, 192.0f, 192.0f), brush);
                brush->Release();
            }
            hr = context->EndDraw();
        }
        if (bitmap) bitmap->Release();
        if (context) context->Release();
        if (FAILED(hr)) break;

        // Reading a pixel back makes the renderer finish the frame, so its time is in the measurement.
        d3d_context->CopySubresourceRegion(staging, 0, 0, 0, 0, target, 0, &box);
        if (SUCCEEDED(d3d_context->Map(staging, 0, D3D11_MAP_READ, 0, &map)))
        {
            if (*(DWORD *)map.pData != ((i & 1) ? 0xff00ff00 : 0xff0000ff)) drawn = false;
            d3d_context->Unmap(staging, 0);
        }
        else drawn = false;
        QueryPerformanceCounter(&end);
        ms[i] = (end.QuadPart - start.QuadPart) * 1000.0 / frequency.QuadPart;
    }
    sprintf(detail, "hr 0x%08lx", hr);
    check(SUCCEEDED(hr) && drawn, "every device context made on one device draws", detail);

    double first = SUCCEEDED(hr) ? ms[0] : 0.0, later = 0.0;
    if (SUCCEEDED(hr))
    {
        qsort(ms + 1, contexts - 1, sizeof(*ms), [](const void *a, const void *b) -> int
              { double d = *(const double *)a - *(const double *)b; return d < 0 ? -1 : d > 0; });
        later = ms[1 + (contexts - 1) / 2];
    }
    sprintf(detail, "first %.1f ms, later ones %.1f ms (median)", first, later);
    check(SUCCEEDED(hr) && later * 3 < first, "a later device context takes less than a third of the first one's time", detail);
    printf("contexts: %s\n", detail);
    // Nothing is released: the program ends after its checks.
}

int main()
{
    char detail[128];
    HRESULT hr = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    IWICImagingFactory *wic = nullptr;
    IWICBitmap *surface = nullptr;
    ID2D1Factory1 *factory = nullptr;
    ID2D1RenderTarget *rt = nullptr;
    ID2D1DeviceContext *dc = nullptr;
    ID2D1Bitmap *source = nullptr, *shared = nullptr;

    const char *step = "COM";
    if (SUCCEEDED(hr)) { step = "WIC factory"; hr = CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&wic)); }
    if (SUCCEEDED(hr)) { step = "WIC bitmap"; hr = wic->CreateBitmap(16, 16, GUID_WICPixelFormat32bppPBGRA, WICBitmapCacheOnLoad, &surface); }
    if (SUCCEEDED(hr)) { step = "Direct2D factory"; hr = D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, __uuidof(ID2D1Factory1), nullptr, (void **)&factory); }
    if (SUCCEEDED(hr)) { step = "render target"; hr = factory->CreateWicBitmapRenderTarget(surface, D2D1::RenderTargetProperties(D2D1_RENDER_TARGET_TYPE_DEFAULT,
            D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED)), &rt); }
    if (SUCCEEDED(hr)) { step = "device context"; hr = rt->QueryInterface(__uuidof(ID2D1DeviceContext), (void **)&dc); }
    if (FAILED(hr)) { printf("FAIL: nothing to test with: %s failed (0x%08lx)\n", step, hr); return 1; }

    // 0025: a bitmap shared from another bitmap draws that bitmap's pixels.
    static DWORD red[8 * 8];
    for (DWORD &pixel : red) pixel = 0xffff0000;
    hr = rt->CreateBitmap(D2D1::SizeU(8, 8), red, 8 * 4,
            D2D1::BitmapProperties(D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED)), &source);
    // With properties given, as Excel does: without them the source's options were used and it worked.
    D2D1_BITMAP_PROPERTIES like_source = D2D1::BitmapProperties();
    if (SUCCEEDED(hr)) hr = rt->CreateSharedBitmap(__uuidof(ID2D1Bitmap), source, &like_source, &shared);
    DWORD pixel = 0;
    if (SUCCEEDED(hr))
    {
        rt->BeginDraw();
        rt->Clear(D2D1::ColorF(D2D1::ColorF::White));
        rt->DrawBitmap(shared, D2D1::RectF(0, 0, 16, 16), 1.0f, D2D1_BITMAP_INTERPOLATION_MODE_NEAREST_NEIGHBOR);
        hr = rt->EndDraw();
        IWICBitmapLock *lock;
        WICRect whole = { 0, 0, 16, 16 };
        if (SUCCEEDED(surface->Lock(&whole, WICBitmapLockRead, &lock)))
        {
            UINT size, stride; BYTE *data;
            lock->GetStride(&stride); lock->GetDataPointer(&size, &data);
            pixel = *(DWORD *)(data + 8 * stride + 8 * 4);
            lock->Release();
        }
    }
    sprintf(detail, "hr 0x%08lx, pixel %08lx, expected ffff0000", hr, pixel);
    check(SUCCEEDED(hr) && pixel == 0xffff0000, "a bitmap shared from a bitmap draws its pixels", detail);

    // 0026: the three built-in effects Excel creates that were missing.
    static const struct { const CLSID *id; const char *name; } effects[] =
    {
        { &CLSID_D2D13DTransform, "3D transform" }, { &CLSID_D2D1Atlas, "atlas" }, { &CLSID_D2D1Tile, "tile" },
    };
    bool all = true; detail[0] = 0;
    for (const auto &e : effects)
    {
        ID2D1Effect *effect = nullptr;
        hr = dc->CreateEffect(*e.id, &effect);
        if (FAILED(hr)) { all = false; sprintf(detail + strlen(detail), "%s 0x%08lx ", e.name, hr); }
        if (effect) effect->Release();
    }
    check(all, "the 3D transform, atlas and tile effects exist", detail);

    // 0027: an effect whose graph holds a node that is not a draw transform can be created.
    static const WCHAR description[] =
        L"<?xml version='1.0'?><Effect><Property name='DisplayName' type='string' value='OffsetOnly'/>"
        L"<Property name='Author' type='string' value='Harbor'/><Property name='Category' type='string' value='Test'/>"
        L"<Property name='Description' type='string' value='One offset node'/><Inputs><Input name='Source'/></Inputs></Effect>";
    ID2D1Effect *own = nullptr;
    hr = factory->RegisterEffectFromString(CLSID_OffsetOnly, description, nullptr, 0, OffsetOnly::create);
    if (SUCCEEDED(hr)) hr = dc->CreateEffect(CLSID_OffsetOnly, &own);
    sprintf(detail, "hr 0x%08lx", hr);
    check(SUCCEEDED(hr), "an effect with a node that is not a draw transform can be created", detail);
    if (own) own->Release();

    // 0051: the device context doesn't offer ID2D1DeviceContext5, whose CreateSvgDocument() Wine only stubs. (When
    // Wine can make SVG documents, this check has to call that method instead.)
    static const GUID iid_device_context5 = {0x7836d248, 0x68cc, 0x4df6, {0xb9, 0xe8, 0xde, 0x99, 0x1b, 0xf6, 0x2e, 0xb7}};
    IUnknown *dc5 = nullptr;
    hr = dc->QueryInterface(iid_device_context5, (void **)&dc5);
    sprintf(detail, "QueryInterface 0x%08lx", hr);
    check(hr == E_NOINTERFACE, "a device context that can't make SVG documents doesn't offer the interface for them", detail);
    if (dc5) dc5->Release();

    contexts_on_one_device(factory);

    // 0028: taking an effect's input away again. Crashed (AddRef on NULL), so this is the last check.
    ID2D1Effect *tile = nullptr;
    hr = dc->CreateEffect(CLSID_D2D1Tile, &tile);
    if (FAILED(hr)) hr = dc->CreateEffect(CLSID_D2D1Crop, &tile);   // exists without 0026
    ID2D1Image *input = (ID2D1Image *)1;
    if (SUCCEEDED(hr))
    {
        tile->SetInput(0, source);
        tile->SetInput(0, nullptr);
        tile->GetInput(0, &input);
    }
    sprintf(detail, "hr 0x%08lx, input %p", hr, (void *)input);
    check(SUCCEEDED(hr) && !input, "an effect's input can be cleared", detail);
    return failed;
}
