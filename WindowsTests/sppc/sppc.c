/* The licence store in sppc (Wine patch 0054, #96): a program's licence files are kept and read back, and
 * nothing is ever reported as licensed. Prints one PASS or FAIL line per check; exits 1 on any FAIL.
 * The licences are made up here, in the shape of the files Microsoft 365 installs; none of its are used. */
#include <windows.h>
#include <stdio.h>
#include <string.h>
#include <wchar.h>

typedef GUID SLID;
typedef struct { SLID sku; int status; DWORD grace, total, reason; UINT64 validity; } STATUS;

static HMODULE sppc;
static int failed;

static void check(int ok, const char *what)
{
    printf("%s: %s\n", ok ? "PASS" : "FAIL", what);
    if (!ok) failed = 1;
}

#define F(type, name) ((type)(void *)GetProcAddress(sppc, name))
typedef HRESULT (WINAPI *install_t)(void *, UINT, const BYTE *, SLID *);
typedef HRESULT (WINAPI *list_t)(void *, UINT, const SLID *, UINT, UINT *, SLID **);
typedef HRESULT (WINAPI *info_t)(void *, const SLID *, const WCHAR *, UINT *, UINT *, BYTE **);
typedef HRESULT (WINAPI *policy_t)(void *, const WCHAR *, DWORD *);
typedef HRESULT (WINAPI *status_t)(void *, const SLID *, const SLID *, const WCHAR *, UINT *, STATUS **);
typedef HRESULT (WINAPI *consume_t)(void *, const SLID *, const SLID *, const WCHAR *, void *);
typedef HRESULT (WINAPI *load_t)(const SLID *, const SLID *, DWORD, void **);
typedef HRESULT (WINAPI *proof_t)(void *, const WCHAR *, const WCHAR *, UINT, BYTE *, SLID *);

static const SLID sku_grace = {0x11111111, 0x1111, 0x1111, {0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x11}};
static const SLID sku_retail = {0x22222222, 0x2222, 0x2222, {0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22}};
static const SLID lic_grace = {0xaaaaaaaa, 0xaaaa, 0xaaaa, {0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa}};
static const SLID lic_retail = {0xbbbbbbbb, 0xbbbb, 0xbbbb, {0xbb, 0xbb, 0xbb, 0xbb, 0xbb, 0xbb, 0xbb, 0xbb}};

static const char file_one[] =
    "<?xml version=\"1.0\" encoding=\"utf-8\"?><rg:licenseGroup xmlns:rg=\"urn:mpeg:mpeg21:2003:01-REL-R-NS\">"
    "<r:license xmlns:r=\"urn:mpeg:mpeg21:2003:01-REL-R-NS\" licenseId=\"{aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa}\">"
    "<tm:infoStr name=\"productSkuId\">{11111111-1111-1111-1111-111111111111}</tm:infoStr>"
    "<tm:infoStr name=\"Family\">FixtureSuite_Grace</tm:infoStr>"
    "<sl:policyInt attributes=\"override-only\" name=\"fixture-days\">5</sl:policyInt>"
    "</r:license></rg:licenseGroup>";
static const char file_two[] =
    "<r:license xmlns:r=\"urn:mpeg:mpeg21:2003:01-REL-R-NS\" licenseId=\"{bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb}\">"
    "<tm:infoStr name=\"productSkuId\">{22222222-2222-2222-2222-222222222222}</tm:infoStr>"
    "<tm:infoStr name=\"Family\">FixtureSuite_Retail</tm:infoStr>"
    "</r:license>";

int main(void)
{
    install_t install; list_t list; info_t license_info, sku_info; policy_t policy; status_t status;
    WCHAR wide[sizeof(file_two)], dir[MAX_PATH], pattern[MAX_PATH];
    SLID first, again, second, *ids = NULL;
    UINT count = 77, type = 0, size = 0, i;
    WIN32_FIND_DATAW found;
    STATUS *states = NULL;
    BYTE *data = NULL;
    DWORD number = 0;
    HANDLE find;
    HRESULT hr;
    void *context = (void *)1;
    int files = 0, licensed = 0;

    if (!(sppc = LoadLibraryW(L"sppc.dll"))) { printf("FAIL: sppc.dll doesn't load\n"); return 1; }
    install = F(install_t, "SLInstallLicense"); list = F(list_t, "SLGetSLIDList");
    license_info = F(info_t, "SLGetLicenseInformation"); sku_info = F(info_t, "SLGetProductSkuInformation");
    policy = F(policy_t, "SLGetPolicyInformationDWORD"); status = F(status_t, "SLGetLicensingStatusInformation");

    /* 1: an empty store has no products and no status */
    hr = status(NULL, NULL, NULL, NULL, &count, &states);
    check(hr == S_OK && count == 0 && list(NULL, 0, NULL, 1, &count, &ids) == (HRESULT)0xC004F012, "an empty store reports no product");

    /* 2: a licence file is kept, once */
    hr = install(NULL, sizeof(file_one) - 1, (const BYTE *)file_one, &first);
    if (install(NULL, sizeof(file_one) - 1, (const BYTE *)file_one, &again) != S_OK) hr = E_FAIL;
    for (i = 0; i < sizeof(file_two); i++) wide[i] = file_two[i];       /* the second one as UTF-16 */
    if (install(NULL, (sizeof(file_two) - 1) * sizeof(WCHAR), (const BYTE *)wide, &second) != S_OK) hr = E_FAIL;
    GetSystemDirectoryW(dir, MAX_PATH);
    swprintf(pattern, MAX_PATH, L"%ls\\spp\\store\\*.xrm-ms", dir);
    if ((find = FindFirstFileW(pattern, &found)) != INVALID_HANDLE_VALUE)
    {
        do files++; while (FindNextFileW(find, &found));
        FindClose(find);
    }
    check(hr == S_OK && !memcmp(&first, &again, sizeof(first)) && memcmp(&first, &second, sizeof(first)) && files == 2,
          "installing keeps each licence file once, under an id from its content");

    /* 3: the lists */
    hr = list(NULL, 2, &first, 3, &count, &ids);
    check(hr == S_OK && count == 1 && !memcmp(&ids[0], &lic_grace, sizeof(SLID)), "a licence file lists its licence");
    hr = list(NULL, 1, &sku_retail, 3, &count, &ids);
    check(hr == S_OK && count == 1 && !memcmp(&ids[0], &lic_retail, sizeof(SLID)), "a product lists its licence (file given as UTF-16)");
    hr = list(NULL, 0, NULL, 1, &count, &ids);
    check(hr == S_OK && count == 2, "the store lists both products");

    /* 4: values, by licence and by product */
    hr = license_info(NULL, &lic_grace, L"family", &type, &size, &data);
    check(hr == S_OK && type == REG_SZ && data && !wcscmp((WCHAR *)data, L"FixtureSuite_Grace") && size == 19 * sizeof(WCHAR),
          "a licence's text value is read, whatever the name's case");
    hr = sku_info(NULL, &sku_grace, L"fixture-days", &type, &size, &data);
    check(hr == S_OK && type == REG_DWORD && size == sizeof(DWORD) && *(DWORD *)data == 5, "a product's number value is read");
    check(sku_info(NULL, &sku_retail, L"fixture-days", &type, &size, &data) == (HRESULT)0xC004F012
          && license_info(NULL, &sku_grace, L"Family", &type, &size, &data) == (HRESULT)0xC004F012
          && sku_info(NULL, &sku_grace, L"Family", &type, NULL, NULL) == E_INVALIDARG,
          "a value or licence that isn't there is not found");
    hr = policy(NULL, L"fixture-days", &number);
    check(hr == S_OK && number == 5, "a policy is answered from the edition that runs before activation");

    /* 5: nothing is licensed */
    hr = status(NULL, NULL, NULL, NULL, &count, &states);
    for (i = 0; hr == S_OK && i < count; i++)
    {
        int grace = !memcmp(&states[i].sku, &sku_grace, sizeof(SLID));
        if (states[i].status != (grace ? 3 : 0) || states[i].reason != (grace ? 0xC004F009 : 0xC004F014)
            || states[i].grace || states[i].total) licensed = 1;
    }
    check(hr == S_OK && count == 2 && !licensed, "every product is unlicensed; the one before activation is in notification, with no grace time");
    hr = status(NULL, NULL, &sku_retail, NULL, &count, &states);
    check(hr == S_OK && count == 1 && states[0].status == 0 && !memcmp(&states[0].sku, &sku_retail, sizeof(SLID)),
          "one product's status alone");

    /* 6: what a program is told when it asks to run, and for a product key */
    check(F(consume_t, "SLConsumeRight")(NULL, NULL, &sku_grace, L"fixture", NULL) == S_OK
          && F(load_t, "SLLoadApplicationPolicies")(NULL, NULL, 0, &context) == (HRESULT)0xC004F002 && !context,
          "the program may run, with no policies loaded");
    check(F(proof_t, "SLInstallProofOfPurchase")(NULL, L"msft:rm/algorithm/pkey/2009", L"XXXXX", 0, NULL, &again) == E_NOTIMPL,
          "a product key is not taken");
    return failed;
}
