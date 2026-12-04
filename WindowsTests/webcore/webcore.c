/* webcore: the stand-in for Windows' account broker (Windows.Security.Authentication.Web.Core, #97), driven the
 * way Office drives it: find the provider, make a request, ask silently, sign in, ask again, find the account.
 * The sign-in helper is played by a script (helper.sh), so no account and no network are involved.
 * Calls go through the raw vtables, so the test builds without the Windows Runtime headers.
 *   webcore.exe            the whole round; prints one PASS/FAIL line per check, exit code 0/1
 *   webcore.exe nohelper   what a program is told when there is no helper */
#include <windows.h>
#include <roapi.h>
#include <winstring.h>
#include <stdio.h>

typedef void *obj;   /* an interface pointer */
#define CALL(o, slot, ...) ((HRESULT (WINAPI *)())(*(void ***)(o))[slot])(o, ##__VA_ARGS__)
#define E_BOUNDS_ ((HRESULT)0x8000000B)

static const GUID IID_AsyncInfo = {0x00000036,0,0,{0xc0,0,0,0,0,0,0,0x46}};
static const GUID IID_AgileObject = {0x94ea2b94,0xe9cc,0x49e0,{0xc0,0xff,0xee,0x64,0xca,0x8f,0x5b,0x90}};
static const GUID IID_ManagerStatics = {0x6aca7c92,0xa581,0x4479,{0x9c,0x10,0x75,0x2e,0xff,0x44,0xfd,0x34}};
static const GUID IID_ManagerStatics4 = {0x54e633fe,0x96e0,0x41e8,{0x98,0x32,0x12,0x98,0x89,0x7c,0x2a,0xaf}};
static const GUID IID_ManagerInterop = {0xf4b8e804,0x811e,0x4436,{0xb6,0x9c,0x44,0xcb,0x67,0xb7,0x20,0x84}};
static const GUID IID_RequestFactory = {0x6cf2141c,0x0ff0,0x4c67,{0xb8,0x4f,0x99,0xdd,0xbe,0x4a,0x72,0xc9}};
static const GUID IID_Request3 = {0x5a755b51,0x3bb1,0x41a5,{0xa6,0x3d,0x90,0xbc,0x32,0xc7,0xdb,0x9a}};
static const GUID IID_Provider2 = {0x4a01eb05,0x4e42,0x41d4,{0xb5,0x18,0xe0,0x08,0xa5,0x16,0x36,0x14}};
static const GUID IID_Account2 = {0x7b56d6f8,0x990b,0x4eb5,{0x94,0xa7,0x56,0x21,0xf3,0xa8,0xb8,0x24}};
/* The two ids Excel was seen to ask for that are made from other ids: IIterable<IKeyValuePair<String,String>>
 * and IAsyncOperation<WebTokenRequestResult>. */
static const GUID IID_StringPairs = {0xe9bdaaf0,0xcbf6,0x5c72,{0xbe,0x90,0x29,0xcb,0xf3,0xa1,0x31,0x9b}};
static const GUID IID_ResultOperation = {0x0a815852,0x7c44,0x5674,{0xb3,0xd2,0xfa,0x2e,0x4c,0x1e,0x46,0xc9}};
static const GUID IID_ResultHandler = {0xdeb54b22,0x70f2,0x55ab,{0x97,0xc0,0x6c,0xbd,0xc5,0xdd,0xb6,0xf0}};

/* slots after IInspectable's six */
enum { STATICS_GET_TOKEN_SILENTLY = 6, STATICS_GET_TOKEN_SILENTLY_WITH_ACCOUNT, STATICS_REQUEST_TOKEN, STATICS_REQUEST_TOKEN_WITH_ACCOUNT,
       STATICS_FIND_ACCOUNT, STATICS_FIND_PROVIDER, STATICS_FIND_PROVIDER_WITH_AUTHORITY };
enum { STATICS4_FIND_ALL_WITH_CLIENT_ID = 7 };
enum { INTEROP_REQUEST_TOKEN_FOR_WINDOW = 6 };
enum { FACTORY_CREATE = 6 };
enum { REQUEST_SCOPE = 7, REQUEST_CLIENT_ID, REQUEST_PROPERTIES = 10 };
enum { PROVIDER_ID = 6, PROVIDER2_AUTHORITY = 7 };
enum { ACCOUNT_PROVIDER = 6, ACCOUNT_USER_NAME, ACCOUNT_STATE, ACCOUNT2_ID = 6, ACCOUNT2_SIGN_OUT = 9 };
enum { RESULT_DATA = 6, RESULT_STATUS, RESULT_ERROR };
enum { RESPONSE_TOKEN = 6, RESPONSE_ACCOUNT = 8 };
enum { ERROR_MESSAGE = 7 };
enum { FIND_RESULT_ACCOUNTS = 6 };
enum { MAP_LOOKUP = 6, MAP_SIZE, MAP_INSERT = 10 };
enum { VIEW_GET_AT = 6, VIEW_SIZE };
enum { ITERABLE_FIRST = 6, ITERATOR_CURRENT = 6, ITERATOR_HAS_CURRENT, ITERATOR_MOVE_NEXT, PAIR_KEY = 6, PAIR_VALUE };
enum { ASYNC_PUT_COMPLETED = 6, ASYNC_GET_RESULTS = 8, INFO_STATUS = 7 };
enum { STATUS_SUCCESS_ = 0, STATUS_INTERACTION_REQUIRED = 3, STATUS_PROVIDER_ERROR = 5 };

static int failed;
static HSTRING str(const WCHAR *s) { HSTRING h = NULL; WindowsCreateString(s, wcslen(s), &h); return h; }
static const WCHAR *text(HSTRING h) { return WindowsGetStringRawBuffer(h, NULL); }
static void check(int ok, const char *what) { printf("%s: %s\n", ok ? "PASS" : "FAIL", what); if (!ok) failed = 1; fflush(stdout); }
static void detail(const char *label, const WCHAR *got) { printf("  %s: %ls\n", label, got); }

static obj statics(const WCHAR *class_name, const GUID *iid)
{
    obj factory = NULL;
    RoGetActivationFactory(str(class_name), iid, &factory);
    return factory;
}

static obj as(obj o, const GUID *iid)
{
    obj other = NULL;
    if (o) CALL(o, 0, iid, &other);
    return other;
}

static int string_is(obj o, int slot, const WCHAR *want)
{
    HSTRING got = NULL;
    if (!o || CALL(o, slot, &got) != S_OK) return 0;
    if (wcscmp(text(got), want)) { detail("got", text(got)); return 0; }
    return 1;
}

/* What an operation ends with, waited for. */
static obj wait_for(obj operation)
{
    obj info = as(operation, &IID_AsyncInfo), result = NULL;
    int status = 0, i;
    if (!info) return NULL;
    for (i = 0; i < 3000 && CALL(info, INFO_STATUS, &status) == S_OK && !status; i++) Sleep(10);
    if (status != 1) { printf("  operation status %d\n", status); return NULL; }
    CALL(operation, ASYNC_GET_RESULTS, &result);
    return result;
}

static int status_of(obj result)
{
    int status = -1;
    if (result) CALL(result, RESULT_STATUS, &status);
    return status;
}

static UINT32 size_of(obj collection)
{
    UINT32 size = 99;
    if (collection) CALL(collection, VIEW_SIZE, &size);   /* the same slot in a map */
    return size;
}

/* A completion handler, as a program hands one to put_Completed. */
struct handler { void **vtbl; LONG ref; HANDLE done; obj operation; int status; };
static HRESULT WINAPI handler_qi(struct handler *h, const GUID *iid, void **out)
{
    static const GUID IID_Unknown = {0x00000000,0,0,{0xc0,0,0,0,0,0,0,0x46}};
    if (memcmp(iid, &IID_Unknown, sizeof(GUID)) && memcmp(iid, &IID_ResultHandler, sizeof(GUID)) && memcmp(iid, &IID_AgileObject, sizeof(GUID)))
    { *out = NULL; return E_NOINTERFACE; }
    InterlockedIncrement(&h->ref); *out = h;
    return S_OK;
}
static ULONG WINAPI handler_addref(struct handler *h) { return InterlockedIncrement(&h->ref); }
static ULONG WINAPI handler_release(struct handler *h) { return InterlockedDecrement(&h->ref); }
static HRESULT WINAPI handler_invoke(struct handler *h, obj operation, int status)
{
    h->operation = operation; h->status = status;
    SetEvent(h->done);
    return S_OK;
}
static void *handler_vtbl[] = { handler_qi, handler_addref, handler_release, handler_invoke };

int main(int argc, char **argv)
{
    static const WCHAR scope[] = L"service::example.invalid::MBI_SSL openid profile", client[] = L"00000000DEADBEEF";
    obj manager, manager4, interop, factory, operation = NULL, provider = NULL, work = NULL, request = NULL, properties = NULL, result = NULL;
    obj data = NULL, response = NULL, account = NULL, error = NULL, found = NULL, accounts = NULL, pairs, iterator = NULL, pair = NULL;
    struct handler handler = { handler_vtbl, 1 };
    HSTRING s = NULL; HRESULT hr; boolean b = 0; int state = 0, n;

    RoInitialize(RO_INIT_MULTITHREADED);

    manager = statics(L"Windows.Security.Authentication.Web.Core.WebAuthenticationCoreManager", &IID_ManagerStatics);
    factory = statics(L"Windows.Security.Authentication.Web.Core.WebTokenRequest", &IID_RequestFactory);
    manager4 = as(manager, &IID_ManagerStatics4); interop = as(manager, &IID_ManagerInterop);
    check(manager && factory && manager4 && interop, "the two classes are there, with the interfaces Office asks them for");
    if (!manager || !factory || !manager4 || !interop) return 1;

    hr = CALL(manager, STATICS_FIND_PROVIDER_WITH_AUTHORITY, str(L"https://login.microsoft.com"), str(L"consumers"), &operation);
    if (hr == S_OK) provider = wait_for(operation);
    check(provider && string_is(provider, PROVIDER_ID, L"https://login.microsoft.com") &&
          string_is(as(provider, &IID_Provider2), PROVIDER2_AUTHORITY, L"consumers"), "the provider of personal accounts is found");
    if (!provider) return 1;

    hr = CALL(factory, FACTORY_CREATE, provider, str(scope), str(client), &request);
    if (hr == S_OK) hr = CALL(request, REQUEST_PROPERTIES, &properties);
    if (hr == S_OK) hr = CALL(properties, MAP_INSERT, str(L"LoginHint"), str(L"anna@example.com"), &b);
    if (hr == S_OK) hr = CALL(properties, MAP_INSERT, str(L"api-version"), str(L"2.0"), &b);
    check(hr == S_OK && string_is(request, REQUEST_SCOPE, scope) && string_is(request, REQUEST_CLIENT_ID, client) && as(request, &IID_Request3) &&
          size_of(properties) == 2 && CALL(properties, MAP_LOOKUP, str(L"api-version"), &s) == S_OK && !wcscmp(text(s), L"2.0") &&
          CALL(properties, MAP_LOOKUP, str(L"missing"), &s) == E_BOUNDS_, "a request keeps what it is made with and its properties");
    if (hr != S_OK) return 1;

    n = 0;
    if ((pairs = as(properties, &IID_StringPairs)) && CALL(pairs, ITERABLE_FIRST, &iterator) == S_OK)
        for (CALL(iterator, ITERATOR_HAS_CURRENT, &b); b; CALL(iterator, ITERATOR_MOVE_NEXT, &b))
            if (CALL(iterator, ITERATOR_CURRENT, &pair) == S_OK && CALL(pair, PAIR_KEY, &s) == S_OK && WindowsGetStringLen(s)) n++;
    check(n == 2, "its properties can be walked through");

    if (argc > 1 && !strcmp(argv[1], "nohelper"))
    {
        hr = CALL(manager, STATICS_GET_TOKEN_SILENTLY, request, &operation);
        check(hr == S_OK && status_of(wait_for(operation)) == STATUS_INTERACTION_REQUIRED, "without a helper nobody is signed in");
        hr = CALL(manager, STATICS_REQUEST_TOKEN, request, &operation);
        check(hr == S_OK && status_of(wait_for(operation)) == STATUS_PROVIDER_ERROR, "without a helper a sign-in fails with an error");
        return failed;
    }

    hr = CALL(manager, STATICS_GET_TOKEN_SILENTLY, request, &operation);
    if (hr == S_OK && (result = wait_for(operation))) { CALL(result, RESULT_DATA, &data); CALL(result, RESULT_ERROR, &error); }
    check(status_of(result) == STATUS_INTERACTION_REQUIRED && size_of(data) == 0 && error && CALL(error, ERROR_MESSAGE, &s) == S_OK && WindowsGetStringLen(s),
          "with nobody signed in, a silent request says that the user has to sign in");

    hr = CALL(manager4, STATICS4_FIND_ALL_WITH_CLIENT_ID, provider, str(client), &operation);
    if (hr == S_OK && (found = wait_for(operation))) CALL(found, FIND_RESULT_ACCOUNTS, &accounts);
    check(found && size_of(accounts) == 0, "and no account is found");

    /* The sign-in, started as Office starts it: for a window, and told of its end through a handler. */
    handler.done = CreateEventW(NULL, TRUE, FALSE, NULL);
    operation = NULL;
    hr = CALL(interop, INTEROP_REQUEST_TOKEN_FOR_WINDOW, GetDesktopWindow(), request, &IID_ResultOperation, &operation);
    if (hr == S_OK) hr = CALL(operation, ASYNC_PUT_COMPLETED, &handler);
    result = NULL;
    if (hr == S_OK && WaitForSingleObject(handler.done, 30000) == WAIT_OBJECT_0 && handler.operation == operation && handler.status == 1)
        CALL(operation, ASYNC_GET_RESULTS, &result);
    data = NULL;
    if (result && CALL(result, RESULT_DATA, &data) == S_OK && size_of(data) == 1 && CALL(data, VIEW_GET_AT, 0, &response) == S_OK)
        CALL(response, RESPONSE_ACCOUNT, &account);
    check(status_of(result) == STATUS_SUCCESS_ && string_is(response, RESPONSE_TOKEN, L"access_token=A-interactive&token_type=bearer&expires_in=3600") &&
          string_is(account, ACCOUNT_USER_NAME, L"anna@example.com") && string_is(as(account, &IID_Account2), ACCOUNT2_ID, L"00000000-0000-0000-1234-56789abcdef0") &&
          CALL(account, ACCOUNT_STATE, &state) == S_OK && state == 1, "a sign-in ends with the token and the account the helper handed over");

    result = response = data = NULL;
    hr = CALL(manager, STATICS_GET_TOKEN_SILENTLY_WITH_ACCOUNT, request, account, &operation);
    if (hr == S_OK && (result = wait_for(operation)) && CALL(result, RESULT_DATA, &data) == S_OK) CALL(data, VIEW_GET_AT, 0, &response);
    check(status_of(result) == STATUS_SUCCESS_ && string_is(response, RESPONSE_TOKEN, L"access_token=A-interactive&token_type=bearer&expires_in=3600"),
          "the same request again is answered with the token it already has");

    result = response = data = NULL;
    hr = CALL(factory, FACTORY_CREATE, provider, str(L"https://other.example.invalid/.default"), str(client), &request);
    if (hr == S_OK) hr = CALL(manager, STATICS_GET_TOKEN_SILENTLY, request, &operation);
    if (hr == S_OK && (result = wait_for(operation)) && CALL(result, RESULT_DATA, &data) == S_OK) CALL(data, VIEW_GET_AT, 0, &response);
    check(status_of(result) == STATUS_SUCCESS_ && string_is(response, RESPONSE_TOKEN, L"access_token=A-silent&token_type=bearer&expires_in=3600"),
          "another scope gets a token of its own without asking the user");

    found = accounts = account = NULL;
    hr = CALL(manager4, STATICS4_FIND_ALL_WITH_CLIENT_ID, provider, str(client), &operation);
    if (hr == S_OK && (found = wait_for(operation)) && CALL(found, FIND_RESULT_ACCOUNTS, &accounts) == S_OK) CALL(accounts, VIEW_GET_AT, 0, &account);
    check(size_of(accounts) == 1 && string_is(account, ACCOUNT_USER_NAME, L"anna@example.com"), "the account is found among all accounts");

    account = NULL;
    hr = CALL(manager, STATICS_FIND_ACCOUNT, provider, str(L"00000000-0000-0000-1234-56789ABCDEF0"), &operation);
    if (hr == S_OK) account = wait_for(operation);
    hr = CALL(manager, STATICS_FIND_ACCOUNT, provider, str(L"someone-else"), &operation);
    check(account && string_is(as(account, &IID_Account2), ACCOUNT2_ID, L"00000000-0000-0000-1234-56789abcdef0") && hr == S_OK && !wait_for(operation),
          "and by its id, but not by another");

    /* Work and school accounts are not signed in here. */
    result = found = accounts = NULL;
    hr = CALL(manager, STATICS_FIND_PROVIDER_WITH_AUTHORITY, str(L"https://login.microsoft.com"), str(L"organizations"), &operation);
    if (hr == S_OK) work = wait_for(operation);
    if (work && CALL(factory, FACTORY_CREATE, work, str(scope), str(client), &request) == S_OK &&
        CALL(manager, STATICS_GET_TOKEN_SILENTLY, request, &operation) == S_OK) result = wait_for(operation);
    if (work && CALL(manager4, STATICS4_FIND_ALL_WITH_CLIENT_ID, work, str(client), &operation) == S_OK && (found = wait_for(operation)))
        CALL(found, FIND_RESULT_ACCOUNTS, &accounts);
    check(status_of(result) == STATUS_INTERACTION_REQUIRED && size_of(accounts) == 0, "the provider of work accounts has no account and no token");

    result = NULL;
    hr = account ? CALL(as(account, &IID_Account2), ACCOUNT2_SIGN_OUT, &operation) : E_FAIL;
    if (hr == S_OK)
    {
        obj info = as(operation, &IID_AsyncInfo);
        for (n = 0, state = 0; n < 3000 && CALL(info, INFO_STATUS, &state) == S_OK && !state; n++) Sleep(10);
        CALL(factory, FACTORY_CREATE, provider, str(scope), str(client), &request);
        if (CALL(manager, STATICS_GET_TOKEN_SILENTLY, request, &operation) == S_OK) result = wait_for(operation);
    }
    check(hr == S_OK && state == 1 && status_of(result) == STATUS_INTERACTION_REQUIRED, "after signing out the user has to sign in again");
    return failed;
}
