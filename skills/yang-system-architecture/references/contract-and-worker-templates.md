# 常驻 Worker 生命周期与前后端 OpenAPI 强类型契约参考模板

在执行常驻 Worker 收口（P3）或 OpenAPI 强类型契约贯通（P4）时按需读取本文件。所有模板均不绑定特定业务域，React 与 Vue 3 前端可共用同一套 TypeScript 契约请求层。

## 目录

- [1. 常驻 Worker 并发退出聚合与运行期监督（Rust）](#1-常驻-worker-并发退出聚合与运行期监督rust)
- [2. OpenAPI 离线导出与局部 `definitions` 提升（MySQL / PostgreSQL 通用）](#2-openapi-离线导出与局部-definitions-提升mysql--postgresql-通用)
- [3. 框架无关（React / Vue 3 通用）强类型请求层 `typed-client.ts`](#3-框架无关react--vue-3-通用强类型请求层-typed-clientts)

---

## 1. 常驻 Worker 并发退出聚合与运行期监督（Rust）

> **适用说明**：若项目已依赖 `yang-runtime`，底层任务句柄直接使用 `yang_runtime::shutdown::OwnedTask<()>`；若旧项目未引入 `yang-runtime`，使用下方 1.0 的本地最小 `OwnedTask<T>` 实现替代即可，无需为此强引新 crate。

### 1.0 本地最小 `OwnedTask<T>`（未引入 `yang-runtime` 时）

```rust
use tokio::task::{JoinError, JoinHandle};

pub struct OwnedTask<T> {
    task: JoinHandle<T>,
}

impl<T> OwnedTask<T> {
    pub fn new(task: JoinHandle<T>) -> Self {
        Self { task }
    }

    /// 必须借 `&mut self`：实现 `Drop` 后既不能按值解构或移出字段（E0509），
    /// 也不能在 `&mut self` 上把 `self.task` 按值取出（E0507）；这里通过
    /// `(&mut self.task).await` 重借用 `JoinHandle`（`JoinHandle` 本身实现 `Future`）。
    /// 等待被取消后可再次调用，但任务完成后不得重复调用。
    pub async fn join(&mut self) -> Result<T, JoinError> {
        (&mut self.task).await
    }

    /// 仅需 `&self`：`JoinHandle::is_finished(&self)` 不移动句柄，供运行期看门狗轮询。
    pub fn is_finished(&self) -> bool {
        self.task.is_finished()
    }
}

impl<T> Drop for OwnedTask<T> {
    fn drop(&mut self) {
        self.task.abort();
    }
}
```

### 1.1 `WorkerLifecycle`（并发 join 主从任务 + 完整保留多错误）

```rust
use tokio::sync::watch;
use yang_runtime::shutdown::OwnedTask; // 或 1.0 的本地同形实现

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
    /// `self` 析构时 `WorkerLifecycle::drop` 广播停止信号、`OwnedTask::drop` abort 全部任务；
    /// 但被取消的 future 无法再收集/返回错误，超时须由外层显式记录与告警。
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
- **提前正常退出不是正常停机**：常驻 Worker 未收到停止信号却提前 `return` 时，`join().await` 会得到 `Ok(())`，`shutdown()` 也可能返回 `Ok(())`，仅靠 `shutdown()` 的返回值无法发现“进程半残但探针仍返回 200”。必须在 `bootstrap.rs` 的 `worker_guard` 中轮询**全部**已启动常驻 Worker 的 `has_exited()`，发现任一提前退出就主动广播停止信号、有序等待其余 Worker 退出并以非零码结束进程，交由容器/进程管理器拉起。新增常驻 Worker 前先核查其 `run_loop` 不会因配置关闭而合法提前 `return`（未启用应在 `start` 阶段返回 `None`），防止正常空转触发误停机。
- **外层预算超时取消**：若外层 `ShutdownBudget` 超时并取消 `WorkerLifecycle::shutdown()`，`Drop` 会 abort 尚未结束的任务，但被取消的 `shutdown()` 无法再收集和返回各任务的 `JoinError`；预算层/调用方必须显式记录超时日志或指标，不能把取消当成“所有 Worker 已确认优雅退出”。

### 1.2 `bootstrap.rs` 的 `worker_guard` 示意

> 以下仅示意 `bootstrap.rs` 中看门狗与 `axum::serve` 的并发关系（5 秒周期 + `tokio::select!`），`shutdown_all`、`shutdown_signal` 等辅助函数按项目现有实现适配。

```rust
// 示意：bootstrap.rs 中 5 秒轮询 worker_guard 与 axum::serve/Signal 放进同一 tokio::select!
enum ExitCause {
    Server(anyhow::Result<()>),
    WorkerExited,
    Signal,
}

let mut guard_tick = tokio::time::interval(Duration::from_secs(5));
guard_tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);

let exit_cause = tokio::select! {
    result = axum::serve(listener, app) => ExitCause::Server(result.map_err(anyhow::Error::from)),
    _ = async {
        loop {
            guard_tick.tick().await;
            if workers.iter().any(|worker| worker.has_exited()) {
                break;
            }
        }
    } => ExitCause::WorkerExited,
    _ = shutdown_signal() => ExitCause::Signal,
};

match exit_cause {
    ExitCause::WorkerExited => {
        tracing::error!("检测到常驻 Worker 提前退出，触发有序停机");
        if let Err(err) = shutdown_all(workers).await {
            tracing::error!("{err:#}");
        }
        std::process::exit(1);
    }
    ExitCause::Signal => {
        if let Err(err) = shutdown_all(workers).await {
            tracing::error!("{err:#}");
            std::process::exit(1);
        }
    }
    ExitCause::Server(result) => {
        if let Err(err) = result {
            tracing::error!("{err:#}");
            if let Err(err) = shutdown_all(workers).await {
                tracing::error!("{err:#}");
            }
            std::process::exit(1);
        }
    }
}
```

---

## 2. OpenAPI 离线导出与局部 `definitions` 提升（MySQL / PostgreSQL 通用）

### 2.1 `examples/openapi-dump.rs` 要点
- 使用 `connect_lazy` 构造惰性连接池（PostgreSQL 项目用 `PgPoolOptions::new().connect_lazy("postgres://unused:unused@127.0.0.1:5432/unused")`，MySQL 用 `MySqlPoolOptions::new().connect_lazy(...)`），**零真实网络连接**。
- **条件注册完整性**：若 `build_app` 根据配置开关条件挂载部分模块/Action，必须在 `openapi-dump.rs` 中注入使全部业务路由均被挂载的本地非敏感占位配置，否则生成的 `openapi.json` 会漏接口。
- `Cargo.toml` 中确保 `yang-base` 启用 `"openapi"` feature。
- **先核对目标 `yang-base` 版本与能力再动手**：确认目标版本确实支持 `"openapi"` feature、`schemars` 派生/导出与 `output_schema` 等所需能力；若目标版本不支持，明确标记为阻塞并记录缺失项（升级依赖或调整方案），不要假设这些接口存在后直接编写。

### 2.2 `scripts/dump_openapi.py` 局部引用提升原理
- `schemars` 为每个 Action 输入/输出生成的 draft-07 JSON Schema 会把嵌套类型放在该节点局部的 `"definitions": { "Foo": ... }` 下，并用 `"$ref": "#/definitions/Foo"` 引用。
- **为什么不在入库的 `openapi.json` 里直接删掉局部 `definitions`**：若前端有逐个 operation schema 独立喂给 Ajv 编译的契约测试，每个 schema 必须自包含其 `definitions`。
- 因此 `dump_openapi.py` 保持入库的 `openapi.json` 为后端原始输出，在生成 `api-types.ts` 前于临时副本上将各子节点的 `definitions` 去重提升至 `#/components/schemas/Foo`（同名异构自动加 `__2` 后缀）并重写 `$ref`，随后在 `frontend/` 工作目录下自适应锁文件调用包管理器（存在 `pnpm-lock.yaml` 用 `pnpm exec openapi-typescript`，存在 `package-lock.json` 用 `npx --no-install openapi-typescript`）。`--check` 模式全程在 `tempfile.TemporaryDirectory()` 中生成并与工作区逐字节比对。

---

## 3. 框架无关（React / Vue 3 通用）强类型请求层 `typed-client.ts`

以下代码零 UI 框架依赖，可直接放入 React 或 Vue 3 项目的 `frontend/src/engine/http/typed-client.ts`。

> **401 刷新不在本模板内**：模板**不实现** 401 自动刷新 token。调用方或项目级拦截器必须在外部包裹 `requestTypedJson` / `requestTypedBlob`（捕获 `ApiError.status === 401`，刷新 token 一次后重试），不要依赖本文件的请求辅助函数自动续期或重放。
>
> **基址防重叠警告**：`yang-base` 导出的 OpenAPI 路径键本身已包含完整前缀（如 `"/api/master/{entity}"` 或 `"/api/v1/..."`）。旧项目若原本配置了 `API_BASE = "/api"`，在 `typed-client.ts` 中 **`apiBase` 必须设为空串 `""`（或仅填跨域 origin 如 `"https://example.com"`）**，严禁再拼 `"/api"` 造成 `"/api/api/..."`！

```ts
import type { paths } from "../contracts/api-types";

export type ApiPaths = paths;
export type HttpMethod = "GET" | "POST" | "PUT" | "PATCH" | "DELETE";

type Prop<T, K extends PropertyKey> = {
  [P in K]: P extends keyof T ? T[P] : never;
}[K];

type IsOptionalKey<T, K extends PropertyKey> = K extends keyof T
  ? {} extends Pick<T, K>
    ? true
    : false
  : true;

// 兼容 openapi-typescript v6 路径项缺方法键（无 TS2536）与 v7 的 `method?: never`
type OperationFor<P extends keyof ApiPaths, M extends HttpMethod> = Exclude<
  Prop<ApiPaths[P], Lowercase<M>>,
  undefined
>;

export type JsonPaths<M extends HttpMethod = HttpMethod> = M extends HttpMethod
  ? {
      [P in keyof ApiPaths]: [OperationFor<P, M>] extends [never] ? never : P;
    }[keyof ApiPaths]
  : never;

type ParametersOf<Op> = Exclude<Prop<Op, "parameters">, undefined>;

type PathParams<Op> = [ParametersOf<Op>] extends [never]
  ? never
  : Exclude<Prop<ParametersOf<Op>, "path">, undefined>;

type QueryParams<Op> = [ParametersOf<Op>] extends [never]
  ? never
  : Exclude<Prop<ParametersOf<Op>, "query">, undefined>;

type RequiredQueryParams<Op> = [QueryParams<Op>] extends [never]
  ? never
  : IsOptionalKey<ParametersOf<Op>, "query"> extends true
    ? never
    : QueryParams<Op>;

type RequestBodyOf<Op> = Exclude<Prop<Op, "requestBody">, undefined>;

type JsonContentOf<Op> = [RequestBodyOf<Op>] extends [never]
  ? never
  : Exclude<Prop<RequestBodyOf<Op>, "content">, undefined>;

type JsonBody<Op> = [JsonContentOf<Op>] extends [never]
  ? never
  : Exclude<Prop<JsonContentOf<Op>, "application/json">, undefined>;

// GET/DELETE 的 `requestBody?: never` 必须解析为 never，而不是 unknown
type OptionalJsonBody<Op> = [JsonBody<Op>] extends [never]
  ? never
  : IsOptionalKey<Op, "requestBody"> extends true
    ? JsonBody<Op>
    : never;

// 只有 requestBody 在 OpenAPI 中声明为 required 时，调用侧 body 才必填
type RequiredJsonBody<Op> = [JsonBody<Op>] extends [never]
  ? never
  : IsOptionalKey<Op, "requestBody"> extends false
    ? JsonBody<Op>
    : never;

type SuccessStatuses = 200 | 201 | 202 | 203 | 204 | 205 | 206 | 207 | 208 | 226;

// 仅当 `code` 是必填的 number 字段时才视为后端信封（与运行时 isEnvelope 一致）；
// 非信封 JSON（如 { id: 42 } 或 { code?: number }）原样返回
type IsEnvelope<Body> =
  "code" extends keyof Body
    ? IsOptionalKey<Body, "code"> extends true
      ? false
      : Prop<Body, "code"> extends number
        ? true
        : false
    : false;

// 信封有 data 解包 data（保留可选 data 的 undefined），无 data 的信封返回 undefined
type UnwrapBody<Body> = Body extends unknown
  ? [IsEnvelope<Body>] extends [true]
    ? "data" extends keyof Body
      ? Prop<Body, "data">
      : undefined
    : Body
  : never;

type SuccessBodyOfResponse<Response> = Response extends { content: infer Content }
  ? [Content] extends [never]
    ? never
    : Exclude<Prop<Content, "application/json">, undefined>
  : never;

// 2xx 响应按状态联合：200/201/... 的 JSON body 各自解包后求并集，204/205 返回 undefined
export type SuccessEnvelopeData<Op> = Op extends { responses: infer R }
  ? [Extract<keyof R, SuccessStatuses>] extends [never]
    ? undefined
    : {
        [S in Extract<keyof R, SuccessStatuses>]: S extends 204 | 205
          ? undefined
          : [SuccessBodyOfResponse<R[S]>] extends [never]
            ? undefined
            : UnwrapBody<SuccessBodyOfResponse<R[S]>>;
      }[Extract<keyof R, SuccessStatuses>]
  : undefined;

export type BaseRequestOptions = {
  accessToken?: string;
  signal?: AbortSignal;
  credentials?: RequestCredentials;
  headers?: HeadersInit;
  timeoutMs?: number;
};

type PathOption<Op> = [PathParams<Op>] extends [never]
  ? { params?: never }
  : { params: PathParams<Op> };
type QueryOption<Op> = [QueryParams<Op>] extends [never]
  ? { query?: never }
  : IsOptionalKey<ParametersOf<Op>, "query"> extends true
    ? { query?: QueryParams<Op> }
    : { query: QueryParams<Op> };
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
  PathParams<OperationFor<P, M>>,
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

type ApiEnvelope = { code: number; message?: string; data?: unknown };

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

function isEnvelope(payload: unknown): payload is ApiEnvelope {
  return (
    typeof payload === "object" &&
    payload !== null &&
    !Array.isArray(payload) &&
    typeof (payload as { code?: unknown }).code === "number"
  );
}

function readMessage(payload: unknown): string | undefined {
  if (
    typeof payload === "object" &&
    payload !== null &&
    "message" in payload &&
    typeof (payload as { message?: unknown }).message === "string" &&
    (payload as { message: string }).message.trim() !== ""
  ) {
    return (payload as { message: string }).message;
  }
  return undefined;
}

function isJsonContentType(contentType: string): boolean {
  return /^\s*application\/(?:[\w.+-]+\+)?json\b/i.test(contentType);
}

function isAttachmentDisposition(response: Response): boolean {
  return /^\s*attachment\b/i.test(response.headers.get("content-disposition") ?? "");
}

function parseJsonText(text: string): { ok: true; value: unknown } | { ok: false } {
  if (text.trim() === "") return { ok: false };
  try {
    return { ok: true, value: JSON.parse(text) as unknown };
  } catch {
    return { ok: false };
  }
}

// 超时定时器与外部 AbortSignal 监听必须覆盖响应体消费的全过程，统一在 finally 清理
async function sendRaw<T>(
  method: HttpMethod,
  path: string,
  options: RuntimeOptions,
  accept: string,
  consume: (response: Response) => Promise<T>,
): Promise<T> {
  const controller = new AbortController();
  const timer = setTimeout(
    () => controller.abort(new DOMException("请求超时", "TimeoutError")),
    options.timeoutMs ?? 60_000,
  );
  const onAbort = () => controller.abort(options.signal?.reason);
  if (options.signal?.aborted) {
    controller.abort(options.signal.reason);
  } else {
    options.signal?.addEventListener("abort", onAbort, { once: true });
  }
  try {
    const headers = new Headers(options.headers);
    if (!headers.has("Accept")) {
      headers.set("Accept", accept);
    }
    const hasBody = options.body !== undefined;
    if (hasBody && !headers.has("Content-Type")) {
      headers.set("Content-Type", "application/json");
    }
    if (options.accessToken?.trim()) {
      headers.set("Authorization", `Bearer ${options.accessToken.trim()}`);
    }
    const response = await fetch(buildUrl(path, options.params, options.query), {
      method,
      headers,
      body: hasBody ? JSON.stringify(options.body) : undefined,
      credentials: options.credentials ?? "include",
      signal: controller.signal,
    });
    return await consume(response);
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
  type Result = SuccessEnvelopeData<OperationFor<P, M>>;

  return sendRaw<Result>(
    method,
    String(path),
    options,
    "application/json",
    async (response) => {
      const requestId = response.headers.get("x-request-id") ?? undefined;

      if (response.status === 204 || response.status === 205) {
        return undefined as unknown as Result;
      }

      const text = await response.text();
      if (text.trim() === "") {
        if (!response.ok) {
          throw new ApiError(`HTTP ${response.status}`, {
            status: response.status,
            requestId,
          });
        }
        return undefined as unknown as Result;
      }

      const parsed = parseJsonText(text);
      if (!parsed.ok) {
        throw new ApiError(
          response.ok
            ? "服务端返回了非 JSON 响应"
            : `HTTP ${response.status}：服务端返回了非 JSON 错误响应`,
          {
            status: response.status,
            requestId,
            details: text.slice(0, 500),
          },
        );
      }

      const payload = parsed.value;
      if (isEnvelope(payload)) {
        if (!response.ok || payload.code !== 0) {
          throw new ApiError(
            payload.message ??
              (response.ok ? `业务错误（code=${payload.code}）` : `HTTP ${response.status}`),
            {
              status: response.status,
              code: payload.code,
              requestId,
              details: payload,
            },
          );
        }
        return ("data" in payload ? payload.data : undefined) as unknown as Result;
      }

      if (!response.ok) {
        throw new ApiError(readMessage(payload) ?? `HTTP ${response.status}`, {
          status: response.status,
          requestId,
          details: payload,
        });
      }

      return payload as Result;
    },
  );
}

export async function requestTypedBlob<M extends HttpMethod, P extends JsonPaths<M>>(
  method: M,
  path: P,
  ...args: TypedRequestArgs<P, M>
): Promise<Blob> {
  const options = (args[0] ?? {}) as RuntimeOptions;

  return sendRaw<Blob>(
    method,
    String(path),
    options,
    "*/*",
    async (response) => {
      const requestId = response.headers.get("x-request-id") ?? undefined;
      const contentType = response.headers.get("content-type") ?? "";

      if (!response.ok) {
        const text = await response.text();
        const parsed = parseJsonText(text);
        const payload = parsed.ok ? parsed.value : undefined;
        if (isEnvelope(payload)) {
          throw new ApiError(payload.message ?? `HTTP ${response.status}`, {
            status: response.status,
            code: payload.code,
            requestId,
            details: payload,
          });
        }
        throw new ApiError(readMessage(payload) ?? `HTTP ${response.status}`, {
          status: response.status,
          requestId,
          details: payload ?? (text.trim() !== "" ? text.slice(0, 500) : undefined),
        });
      }

      if (response.status === 204 || response.status === 205) {
        return new Blob([], { type: contentType });
      }

      if (isJsonContentType(contentType) && !isAttachmentDisposition(response)) {
        const text = await response.text();
        const parsed = parseJsonText(text);
        const payload = parsed.ok ? parsed.value : undefined;
        if (isEnvelope(payload)) {
          throw new ApiError(payload.message ?? "服务端未返回文件内容", {
            status: response.status,
            code: payload.code,
            requestId,
            details: payload,
          });
        }
        throw new ApiError(readMessage(payload) ?? "服务端未返回文件内容", {
          status: response.status,
          requestId,
          details: payload ?? (text.trim() !== "" ? text.slice(0, 500) : undefined),
        });
      }

      return response.blob();
    },
  );
}
```

**调用侧硬规范**：
- 带路径参数的接口一律传**字面量模板**：`requestTypedJson("POST", "/api/vouchers/{id}/transition", { params: { id }, body })`。
- 大文件或附件预览下载必须接收 `signal?: AbortSignal` 并在弹窗卸载/切换文件时调用 `controller.abort()`；捕获异常时先忽略 `signal.aborted`（`DOMException("AbortError")`），真实服务端失败必须透出后端 `ApiError.message`，禁止一律吞成静态泛化文案。
- 401 刷新重放必须由调用方/项目拦截器在 `requestTypedJson` / `requestTypedBlob` 外层包裹完成（捕获 `ApiError.status === 401` 后刷新一次并重试），模板本身不负责自动续期。
