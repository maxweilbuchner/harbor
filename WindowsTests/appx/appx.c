/* The package manager's IPackageManager6 (Wine patch 0055, #114): Microsoft 365's installer asks it to
 * provision app packages and crashed when the interface wasn't there. Harbor has no app packages, so the
 * call must fail in a way a caller can handle. Prints one PASS or FAIL line per check; exits 1 on any FAIL. */
#include <windows.h>
#include <roapi.h>
#include <winstring.h>
#include <stdio.h>

static int failed;

static void check(int ok, const char *what)
{
    printf("%s: %s\n", ok ? "PASS" : "FAIL", what);
    if (!ok) failed = 1;
}

/* IPackageManager6 as Windows lays it out: IInspectable's six methods, then its own. */
typedef struct manager6 { struct manager6_vtbl *vtbl; } manager6;
struct manager6_vtbl
{
    HRESULT (WINAPI *QueryInterface)(manager6 *, REFIID, void **);
    ULONG (WINAPI *AddRef)(manager6 *);
    ULONG (WINAPI *Release)(manager6 *);
    void *GetIids, *GetRuntimeClassName, *GetTrustLevel;
    HRESULT (WINAPI *ProvisionPackageForAllUsersAsync)(manager6 *, HSTRING, IUnknown **);
    void *AddPackageByAppInstallerFileAsync, *RequestAddPackageByAppInstallerFileAsync;
    HRESULT (WINAPI *AddPackageToVolumeAndRelatedSetAsync)(manager6 *, void *uri, void *dependencies, int options, void *volume,
                                                           void *optional_names, void *to_install, void *related, IUnknown **);
};
static const GUID IID_manager6 = {0x0847e909, 0x53cd, 0x4e4f, {0x83, 0x2e, 0x57, 0xd1, 0x80, 0xf6, 0xe4, 0x47}};

int main(void)
{
    static const WCHAR class[] = L"Windows.Management.Deployment.PackageManager", family[] = L"Fixture.Package_0000000000000";
    IUnknown *operation = (IUnknown *)1;
    IInspectable *manager = NULL;
    manager6 *six = NULL;
    HSTRING name, package;
    HRESULT hr;

    RoInitialize(RO_INIT_MULTITHREADED);
    WindowsCreateString(class, wcslen(class), &name);
    WindowsCreateString(family, wcslen(family), &package);

    hr = RoActivateInstance(name, &manager);
    check(hr == S_OK && manager, "the package manager is there");
    if (!manager) return 1;
    hr = manager->lpVtbl->QueryInterface(manager, &IID_manager6, (void **)&six);
    check(hr == S_OK && six, "it has IPackageManager6");
    if (!six) return 1;
    hr = six->vtbl->ProvisionPackageForAllUsersAsync(six, package, &operation);
    check(FAILED(hr) && !operation, "provisioning a package fails plainly, with no operation");
    /* a method with many arguments gets them where Windows puts them: the last one is the result's place */
    operation = (IUnknown *)1;
    hr = six->vtbl->AddPackageToVolumeAndRelatedSetAsync(six, NULL, NULL, 0, NULL, NULL, NULL, NULL, &operation);
    check(FAILED(hr) && !operation, "adding a package fails plainly, with no operation");
    six->vtbl->Release(six);
    manager->lpVtbl->Release(manager);
    WindowsDeleteString(name);
    WindowsDeleteString(package);
    return failed;
}
