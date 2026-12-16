// Link only the distributed V8 archive, as a C++ embedder would.
#include <cstdio>
#include <memory>

#include <libplatform/libplatform.h>
#include <v8.h>

int main() {
  v8::V8::InitializeICUDefaultLocation("");
  auto platform = v8::platform::NewDefaultPlatform();
  v8::V8::InitializePlatform(platform.get());
  v8::V8::Initialize();

  auto allocator = std::unique_ptr<v8::ArrayBuffer::Allocator>(
      v8::ArrayBuffer::Allocator::NewDefaultAllocator());
  v8::Isolate::CreateParams params;
  params.array_buffer_allocator = allocator.get();
  auto* isolate = v8::Isolate::New(params);
  bool passed = false;
  {
    v8::Isolate::Scope scope(isolate);
    v8::HandleScope handles(isolate);
    auto context = v8::Context::New(isolate);
    v8::Context::Scope enter(context);
    v8::TryCatch caught(isolate);
    auto source = v8::String::NewFromUtf8Literal(isolate, R"JS(
      typeof Temporal === 'object' &&
      new Date(1000).toTemporalInstant().epochMilliseconds === 1000 &&
      Temporal.PlainDate.from('2024-01-31').add({months: 1}).day === 29 &&
      Temporal.ZonedDateTime.from('2024-03-10T00:00[America/Los_Angeles]').hoursInDay === 23
    )JS");
    v8::Local<v8::Script> script;
    v8::Local<v8::Value> result;
    passed = v8::Script::Compile(context, source).ToLocal(&script) &&
             script->Run(context).ToLocal(&result) && result->IsTrue();
    if (caught.HasCaught()) {
      v8::String::Utf8Value error(isolate, caught.Exception());
      std::fprintf(stderr, "%s\n", *error);
    }
  }
  isolate->Dispose();
  v8::V8::Dispose();
  v8::V8::DisposePlatform();
  if (!passed) std::fprintf(stderr, "Native Temporal smoke test failed\n");
  return passed ? 0 : 1;
}
