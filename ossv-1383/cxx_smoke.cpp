// OSSV-1383 R1: C++ features on riscv64 Fil-C, in the one-thread mode. The output is compared with the same program
// built by the host compiler (cxx_mode.sh).
#include <algorithm>
#include <cstdio>
#include <exception>
#include <functional>
#include <iostream>
#include <map>
#include <memory>
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>

struct Global {
  int n;
  Global() : n(41) { ++n; }
};
Global global;  // a global constructor

static std::string &greeting() {  // a function-local static with a guard
  static std::string s = std::string("hello, ") + "world";
  return s;
}
static int guard_inits = 0;
static int counted() {
  static int v = ++guard_inits;
  return v;
}

thread_local std::string tls = "tls";  // a thread_local with a destructor

struct Noisy {  // a destructor that unwinding runs
  std::string name;
  std::vector<std::string> *log;
  Noisy(std::string n, std::vector<std::string> *l) : name(std::move(n)), log(l) {}
  ~Noisy() { log->push_back("~" + name); }
};

struct MyError : std::runtime_error {
  int code;
  explicit MyError(int c) : std::runtime_error("my error"), code(c) {}
};

__attribute__((noinline)) static void thrower(int depth, std::vector<std::string> *log) {
  Noisy n("frame" + std::to_string(depth), log);
  if (depth == 0) throw MyError(7);
  thrower(depth - 1, log);
}

struct Base {
  virtual ~Base() {}
  virtual int f() const { return 1; }
};
struct Derived : Base {
  int f() const override { return 2; }
  int g() const { return 7; }
};

int main() {
  std::cout << "global " << global.n << "\n";

  // Exceptions: through frames with destructors, of a class type, of int, rethrown, from the library, stored.
  std::vector<std::string> log;
  try {
    thrower(3, &log);
  } catch (const MyError &e) {
    std::cout << "caught " << e.what() << " code " << e.code << "\n";
  }
  std::cout << "unwound";
  for (auto &s : log) std::cout << " " << s;
  std::cout << "\n";
  try {
    throw 42;
  } catch (int x) {
    std::cout << "caught int " << x << "\n";
  }
  try {
    try {
      throw std::logic_error("inner");
    } catch (...) {
      std::cout << "rethrow\n";
      throw;
    }
  } catch (const std::exception &e) {
    std::cout << "caught again " << e.what() << "\n";
  }
  std::vector<int> small(3);
  try {
    small.at(10) = 1;
  } catch (const std::out_of_range &) {
    std::cout << "out_of_range\n";
  }
  try {
    (void)std::stoi("not a number");
  } catch (const std::invalid_argument &) {
    std::cout << "invalid_argument\n";
  }
  std::exception_ptr ep;
  try {
    throw std::runtime_error("stored");
  } catch (...) {
    ep = std::current_exception();
  }
  try {
    std::rethrow_exception(ep);
  } catch (const std::runtime_error &e) {
    std::cout << "rethrown " << e.what() << "\n";
  }

  // std::string, std::vector, std::map.
  std::string s = greeting();
  s += "!";
  std::cout << s << " " << s.size() << " " << s.substr(7, 5) << " " << s.find("world") << "\n";
  std::vector<int> v;
  for (int i = 0; i < 1000; i++) v.push_back((i * 7919) % 1000);
  std::sort(v.begin(), v.end());
  long sum = 0;
  for (int x : v) sum += x;
  std::cout << "vector " << v.size() << " " << v.front() << " " << v.back() << " " << sum << "\n";
  std::map<std::string, int> m;
  for (int i = 0; i < 100; i++) m["k" + std::to_string(i % 37)] += i;
  std::cout << "map " << m.size() << " " << m.begin()->first << "=" << m.begin()->second << " " << m["k36"] << "\n";

  // The guarded static runs its initializer once.
  counted();
  counted();
  std::cout << "guard " << counted() << " " << guard_inits << "\n";

  // Virtual calls, dynamic_cast, a member function pointer, std::function, shared_ptr.
  std::unique_ptr<Base> b(new Derived);
  const Derived *d = dynamic_cast<const Derived *>(b.get());
  int (Derived::*pm)() const = &Derived::g;
  std::function<int(int)> fn = [&](int x) { return x + d->f(); };
  auto sp = std::make_shared<std::string>("shared");
  auto sp2 = sp;
  std::cout << "virtual " << b->f() << " " << (d->*pm)() << " " << fn(40) << " " << *sp2 << " " << sp.use_count()
            << "\n";

  // Streams and numbers (long double is 128-bit on riscv64).
  std::ostringstream os;
  os << 3.25 << " " << 1e100 << " " << -0.5f << " " << 12345678901234LL << " " << std::hex << 255;
  std::cout << "stream " << os.str() << "\n";
  long double ld = 1.5L;
  ld *= 3;
  std::cout << "long double " << static_cast<double>(ld) << " " << ld << "\n";
  std::cout << "tls " << tls << std::endl;
  return 0;
}
