# 常驻 Worker 生命周期与前后端 OpenAPI 强类型契约参考模板

在执行常驻 Worker 收口（P3）或 OpenAPI 强类型契约贯通（P4）时按需读取本文件。所有模板均不绑定特定业务域，React 与 Vue 3 前端可共用同一套 TypeScript 契约请求层。

---

## 1. 常驻 Worker 并发退出聚合与运行期监督（Rust）

> **适用说明**：若项目已依赖 `yang-runtime`，底层任务句柄用 `yang_runtime::shutdown::OwnedTask<()>`；若旧项目未引入 `yang-runtime`，可用 25 行本地 `OwnedTask`（包装 `tokio::task::JoinHandle<()>` 并在 `Drop` 中 `self.task.abort()`）替代，无需为此强引新 crate。

### 1.1 `WorkerLifecycle`（并发 join 主从任务 + 完整保留多错误）

```rust
use tokio::sync::watch;
use yang_runtime::shutdown::OwnedTask; // 或本地同形包装

pub(crate) struct WorkerLifecycle {
    shutdown: watch::Sender<bool>,
    primary: OwnedTask<()>,
    primary_context: &'static str,
    companions: Vec<(&'static str, OwnedTask<()>)>,
}

impl WorkerLifecycle {
    pub(crate) fn new(
        shutdown: watch::Sender<bool>,
        primary: OwnedTask<()>,
        primary_context: &'static str,
    ) -> Self {
        Self {
            shutdown,
            primary,
            primary_context,
            companions: Vec::new(),
        }
    }

    pub(crate) fn with_companion(
        mut self,
        context: &'static str,
        companion: OwnedTask<()>,
    ) -> Self {
        self.companions.push((context, companion));
        self
    }

    pub(crate) fn has_exited(&self) -> bool {
        self.primary.is_finished() || self.companions.iter().any(|(_, task)| task.is_finished())
    }

    pub(crate) fn request_shutdown(&self) {
        let _ = self.shutdown.send(true);
    }

    /// 广播停止信号后使用纯 `tokio::join!` 并发等待主任务与伴随任务退出（零 `futures` 外部依赖），
    /// 不因首个错误提前返回，也不吞后续错误原因。若外层 ShutdownBudget 超时取消本 future，
    /// `self` 析构时 `OwnedTask::drop` 自动 abort 全部任务。
    pub(crate) async fn shutdown(mut self) -> anyhow::Result<()> {
        let _ = self.shutdown.send(true);
        let Self {
            primary,
            primary_context,
            companions,
            ..
        } = &mut self;

        let primary_fut = async {
            primary
                .join()
                .await
                .err()
                .map(|err| format!("{primary_context}: {err:#}"))
        };
        let companions_fut = async {
            let mut errs = Vec::new();
            for (ctx, task) in companions.iter_mut() {
                if let Err(err) = task.join().await {
                    errs.push(format!("{ctx}: {err:#}"));
                }
            }
            errs
        };

        let (primary_err, companion_errs) = tokio::join!(primary_fut, companions_fut);
        let failures: Vec<String> = primary_err.into_iter().chain(companion_errs).collect();
        if failures.is_empty() {
            Ok(())
        } else {
            Err(anyhow::anyhow!(failures.join("；")))
        }
    }
}

impl Drop for WorkerLifecycle {
    fn drop(&mut self) {
        let _ = self.shutdown.send(true);
    }
}
```

**注意事项**：
- 外层业务 Worker 的 `pub async fn shutdown(self) -> anyhow::Result<()>` 直接写 `self.lifecycle.shutdown().await`，不要再套一层同文案 `.map_err(...)`，避免前缀重复与错误链截断。
- 在 `bootstrap.rs` 中用 5 秒 `tokio::time::interval` 的 `worker_guard` 检查**全部**已启动常驻 Worker 的 `has_exited()`；新增常驻 Worker 前先核查其 `run_loop` 不会因配置关闭而合法提前 `return`（未启用应在 `start` 阶段返回 `None`），防止正常空转触发误停机。

---

## 2. OpenAPI 离线导出与局部 `definitions` 提升（MySQL / PostgreSQL 通用）

### 2.1 `examples/openapi-dump.rs` 要点
- 使用 `connect_lazy` 构造惰性连接池（PostgreSQL 项目用 `PgPoolOptions::new().connect_lazy("postgres://unused:unused@127.0.0.1:5432/unused")`，MySQL 用 `MySqlPoolOptions::new().connect_lazy(...)`），**零真实网络连接**。
- **条件注册完整性**：若 `build_app` 根据配置开关条件挂载部分模块/Action，必须在 `openapi-dump.rs` 中注入使全部业务路由均被挂载的本地非敏感占位配置，否则生成的 `openapi.json` 会漏接口。
- `Cargo.toml` 中确保 `yang-base` 启用 `"openapi"` feature。

### 2.2 `scripts/dump_openapi.py` 局部引用提升原理
- `schemars` 为每个 Action 输入/输出生成的 draft-07 JSON Schema 会把嵌套类型放在该节点局部的 `"definitions": { "Foo": ... }` 下，并用 `"$ref": "#/definitions/Foo"` 引用。
- **为什么不在入库的 `openapi.json` 里直接删掉局部 `definitions`**：若前端有逐个 operation schema 独立喂给 Ajv 编译的契约测试，每个 schema 必须自包含其 `definitions`。
- 因此 `dump_openapi.py` 保持入库的 `openapi.json` 为后端原始输出，在生成 `api-types.ts` 前于临时副本上将各子节点的 `definitions` 去重提升至 `#/components/schemas/Foo`（同名异构自动加 `__2` 后缀）并重写 `$ref`，随后在 `frontend/` 工作目录下自适应锁文件调用包管理器（存在 `pnpm-lock.yaml` 用 `pnpm exec openapi-typescript`，存在 `package-lock.json` 用 `npx --no-install openapi-typescript`）。`--check` 模式全程在 `tempfile.TemporaryDirectory()` 中生成并与工作区逐字节比对。

---

## 3. 框架无关（React / Vue 3 通用）强类型请求层 `typed-client.ts`

以下代码零 UI 框架依赖，可直接放入 React 或 Vue 3 项目的 `frontend/src/engine/http/typed-client.ts`（如需接入 401 自动刷新 token，在 `sendRaw` 外包裹项目的续期重放函数即可）：

> **基址防重叠警告**：`yang-base` 导出的 OpenAPI 路径键本身已包含完整前缀（如 `"/api/master/{entity}"` 或 `"/api/v1/..."`）。旧项目若原本配置了 `API_BASE = "/api"`，在 `typed-client.ts` 中 **`apiBase` 必须设为空串 `""`（或仅填跨域 origin 如 `"https://example.com"`）**，严禁再拼 `"/api"` 造成 `"/api/api/..."`！

```ts
import type { paths } from "../contracts/api-types";

export type ApiPaths = paths;
export type HttpMethod = "GET" | "POST" | "PUT" | "PATCH" | "DELETE";

export class ApiError extends Error {
  readonly status: number;
  readonly code?: number;
  readonly requestId?: string;
  readonly details?: unknown;

  constructor(
    message: string,
    init: { status: number; code?: number; requestId?: string; details?: unknown },
  ) {
    super(message);
    this.name = "ApiError";
    this.status = init.status;
    this.code = init.code;
    this.requestId = init.requestId;
    this.details = init.details;
  }
}

type OperationFor<P extends keyof ApiPaths, M extends HttpMethod> = NonNullable<
  ApiPaths[P][Lowercase<M>]
>;

export type JsonPaths<M extends HttpMethod = HttpMethod> = M extends HttpMethod
  ? {
      [P in keyof ApiPaths]: NonNullable<ApiPaths[P][Lowercase<M>]> extends never ? never : P;
    }[keyof ApiPaths]
  : never;

type SuccessStatuses = 200 | 201 | 202;
type JsonResponseBody<Op> = Op extends { responses: infer R }
  ? {
      [S in SuccessStatuses & keyof R]: R[S] extends {
        content: { "application/json": infer Body };
      }
        ? Body
        : never;
    }[SuccessStatuses & keyof R]
  : Op;

export type SuccessEnvelopeData<T> =
  JsonResponseBody<T> extends infer Body
    ? Body extends { data: infer D }
      ? D
      : "data" extends keyof Body
        ? Exclude<Body["data" & keyof Body], undefined>
        : Body
    : never;

type RequiredPathParams<Op> = Op extends { parameters: { path: infer Path } }
  ? Exclude<Path, undefined> extends never ? never : Path
  : never;
type OptionalQueryParams<Op> = Op extends { parameters: { query?: infer Query } }
  ? Exclude<Query, undefined> extends never ? never : Query
  : never;
type RequiredQueryParams<Op> = Op extends { parameters: { query: infer Query } }
  ? Exclude<Query, undefined> extends never ? never : Query
  : never;
type OptionalJsonBody<Op> = Op extends { requestBody?: { content: { "application/json": infer B } } }
  ? B
  : never;
type RequiredJsonBody<Op> = Op extends { requestBody: { content: { "application/json": infer B } } }
  ? B
  : never;

export type BaseRequestOptions = {
  accessToken?: string;
  signal?: AbortSignal;
  credentials?: RequestCredentials;
  headers?: HeadersInit;
  timeoutMs?: number;
};

type PathOption<Op> = [RequiredPathParams<Op>] extends [never]
  ? { params?: never }
  : { params: RequiredPathParams<Op> };
type QueryOption<Op> = [RequiredQueryParams<Op>] extends [never]
  ? [OptionalQueryParams<Op>] extends [never]
    ? { query?: never }
    : { query?: OptionalQueryParams<Op> }
  : { query: RequiredQueryParams<Op> };
type BodyOption<Op> = [RequiredJsonBody<Op>] extends [never]
  ? [OptionalJsonBody<Op>] extends [never]
    ? { body?: never }
    : { body?: OptionalJsonBody<Op> }
  : { body: RequiredJsonBody<Op> };

export type TypedRequestOptions<P extends keyof ApiPaths, M extends HttpMethod> =
  BaseRequestOptions &
    PathOption<OperationFor<P, M>> &
    QueryOption<OperationFor<P, M>> &
    BodyOption<OperationFor<P, M>>;

type HasRequiredOption<P extends keyof ApiPaths, M extends HttpMethod> = [
  RequiredPathParams<OperationFor<P, M>>,
] extends [never]
  ? [RequiredQueryParams<OperationFor<P, M>>] extends [never]
    ? [RequiredJsonBody<OperationFor<P, M>>] extends [never]
      ? false
      : true
    : true
  : true;

export type TypedRequestArgs<P extends keyof ApiPaths, M extends HttpMethod> =
  HasRequiredOption<P, M> extends true
    ? [options: TypedRequestOptions<P, M>]
    : [options?: TypedRequestOptions<P, M>];

type RuntimeOptions = BaseRequestOptions & {
  params?: Record<string, unknown>;
  query?: Record<string, unknown>;
  body?: unknown;
};

type ApiEnvelope = { code?: number; message?: string; data?: unknown };

const apiBase = ""; // OpenAPI path 模板已带 /api 前缀，默认置空防双拼

export function resolvePath(template: string, params?: Record<string, unknown>): string {
  return template.replace(/\{([^}]+)\}/g, (_matched, key: string) => {
    const value = params?.[key];
    if (value === undefined || value === null || value === "") {
      throw new ApiError(`缺少路径参数 ${key}`, { status: 400 });
    }
    return encodeURIComponent(String(value));
  });
}

function buildUrl(
  template: string,
  params?: Record<string, unknown>,
  query?: Record<string, unknown>,
): string {
  const resolved = resolvePath(template, params);
  if (!query) return `${apiBase}${resolved}`;
  const search = new URLSearchParams();
  for (const [key, value] of Object.entries(query)) {
    if (value === undefined || value === null) continue;
    if (Array.isArray(value)) {
      for (const item of value) {
        if (item !== undefined && item !== null) search.append(key, String(item));
      }
    } else {
      search.append(key, String(value));
    }
  }
  const qs = search.toString();
  return qs ? `${apiBase}${resolved}?${qs}` : `${apiBase}${resolved}`;
}

async function sendRaw(
  method: HttpMethod,
  path: string,
  options: RuntimeOptions,
  accept: string,
): Promise<Response> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(new DOMException("请求超时", "TimeoutError")), options.timeoutMs ?? 60_000);
  const onAbort = () => controller.abort(options.signal?.reason);
  if (options.signal?.aborted) {
    controller.abort(options.signal.reason);
  } else {
    options.signal?.addEventListener("abort", onAbort, { once: true });
  }
  try {
    const headers = new Headers(options.headers);
    headers.set("Accept", accept);
    const hasBody = options.body !== undefined;
    if (hasBody && !headers.has("Content-Type")) {
      headers.set("Content-Type", "application/json");
    }
    if (options.accessToken?.trim()) {
      headers.set("Authorization", `Bearer ${options.accessToken.trim()}`);
    }
    return await fetch(buildUrl(path, options.params, options.query), {
      method,
      headers,
      body: hasBody ? JSON.stringify(options.body) : undefined,
      credentials: options.credentials ?? "include",
      signal: controller.signal,
    });
  } finally {
    clearTimeout(timer);
    options.signal?.removeEventListener("abort", onAbort);
  }
}

export async function requestTypedJson<M extends HttpMethod, P extends JsonPaths<M>>(
  method: M,
  path: P,
  ...args: TypedRequestArgs<P, M>
): Promise<SuccessEnvelopeData<OperationFor<P, M>>> {
  const options = (args[0] ?? {}) as RuntimeOptions;
  const response = await sendRaw(method, String(path), options, "application/json");
  const requestId = response.headers.get("x-request-id") ?? undefined;
  const payload = (await response.json().catch(() => undefined)) as ApiEnvelope | undefined;
  if (!response.ok || payload?.code !== 0) {
    throw new ApiError(payload?.message ?? `HTTP ${response.status}`, {
      status: response.status,
      code: payload?.code,
      requestId,
      details: payload,
    });
  }
  return (payload && "data" in payload ? payload.data : payload) as SuccessEnvelopeData<
    OperationFor<P, M>
  >;
}

export async function requestTypedBlob<M extends HttpMethod, P extends JsonPaths<M>>(
  method: M,
  path: P,
  ...args: TypedRequestArgs<P, M>
): Promise<Blob> {
  const options = (args[0] ?? {}) as RuntimeOptions;
  const response = await sendRaw(method, String(path), options, "*/*");
  const requestId = response.headers.get("x-request-id") ?? undefined;
  const contentType = response.headers.get("content-type") ?? "";
  if (!response.ok || /application\/(?:[\w.+-]+\+)?json/i.test(contentType)) {
    const payload = (await response.json().catch(() => undefined)) as ApiEnvelope | undefined;
    throw new ApiError(
      payload?.message ?? (response.ok ? "服务端未返回文件内容" : `HTTP ${response.status}`),
      { status: response.status, code: payload?.code, requestId, details: payload },
    );
  }
  return response.blob();
}
```

**调用侧硬规范**：
- 带路径参数的接口一律传**字面量模板**：`requestTypedJson("POST", "/api/vouchers/{id}/transition", { params: { id }, body })`。
- 大文件或附件预览下载必须接收 `signal?: AbortSignal` 并在弹窗卸载/切换文件时调用 `controller.abort()`；捕获异常时先忽略 `signal.aborted`（`DOMException("AbortError")`），真实服务端失败必须透出后端 `ApiError.message`，禁止一律吞成静态泛化文案。
