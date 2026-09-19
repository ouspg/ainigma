---
kind: assignment
order: 3
title: "Task 3: Defeating No-eXecute"
navLabel: "Task 3 · Defeating NX"
summary: "Apply return-to-libc and return-oriented programming without an executable stack."
estimatedMinutes: 240
points: 1
files:
  - id: rop-example
    path: assets/src/ROP_hello.py
    language: python
    preview: true
---

In the previous task we executed arbitrary code straight from the stack.
That is a rather simple, old method, and it was prevented a (long) time ago.

The NX bit (no-eXecute) was introduced [^16] to separate the memory used for storing instructions from the memory used for storing data.
Processors will not execute memory pages marked with the NX bit — in practice, the pages that hold only 'data'.

This makes it very hard to execute a payload that lives on the stack, for example when it was stored there as input to the vulnerable program.

But what if we are _not_ executing code on the stack?
This prevention method led to the rise of _code reuse attack techniques_ (ret2libc, ROP, JOP, COOP, etc.). These techniques focus on using existing code to build the functionality we need.
But where do we get that code from?

_The presence of ASLR could also be bypassed with a specific implementation and combination of these techniques, but that is left outside of this task, as it makes things a bit more complicated. Usually it requires information leakage as well. By default, it will probably prevent everything that we are doing next._

Of the techniques mentioned above, we will take a brief look at ret2libc and ROP, two of the basic and original ones.

### A) Return-to-libc (aka ret2libc)

One solution for this is... libraries. Specifically, dynamic libraries, which are loaded when the program is executed.
It is safe to say that a program which uses no libraries at all is very rare.

Library code is not marked non-executable: it consists of ordinary instructions.
By overflowing the stack suitably, we may be able to call library functions with the parameters we want.
We craft the payload so that the overwritten return addresses point into the library.
Functions of the vulnerable program itself can be reused in the same way (see Task 1).

One very common library is **libc** (which probably gave this method its name, 'ret2libc'), and it offers a lot of flexibility. Arguably the most useful function there is _system()_: given _/bin/sh_ as its argument, it starts a shell.
If we pass the correct argument to `system()`, the code is not executed on the stack, but at the address of `system()`. This was one of the earliest methods for bypassing NX protection.

> _**In this task, you should make an example implementation of this ret2libc method. It could be, for example, spawning a local shell. This time, **do not** disable NX protection (do not use the `-z execstack` flag in the compiler). Disabling other protections is still required. As before, make a step-by-step report (what, why, how) including possible source files and the command-line commands that led you to shell access.**_

To be noted:

- You should check whether ASCII Armoring is present on your system. If the address of the `system` function contains null bytes, it is enough to describe how you could have done the task.
- This task is much easier with 32-bit binaries; the function parameters are passed differently than on a 64-bit system. (Stack vs. registers?)

A simple example implementation can be found in [this paper](https://shellblade.net/files/docs/ret2libc.pdf).

Extra: The method was first published [here](https://seclists.org/bugtraq/1997/Aug/63) (Solar Designer, Bugtraq, 1997).

> [!NOTE]
> The external grading system grades this task automatically. It uses the container targets that [docker/README.md](../readings/remote-targets/) describes. You can build the same targets and test your exploit locally before you submit it. Each target is a network service, and it prints the flag when your exploit succeeds. You can prepare with those containers before the external system becomes public. This task is relatively simple - just use the leaked address as base for calculating the payload, with the help of the `glibc` you can get from the provided container.

### B) Return-oriented programming (aka ROP)

The return-to-libc method has some limitations: we depend heavily on the functions and arguments available in the libraries (and in the vulnerable program's text segment).
Sometimes the functionality we want is very hard to implement with existing whole functions alone.
With the plain ret2libc technique, chaining more than a couple of function calls is awkward, because the arguments you place after a return address are themselves interpreted as further return addresses. This is explained further below.

Return-oriented programming (ROP) is the more sophisticated version of ret2libc;
in addition to whole library functions, we reuse **code chunks** (instruction
sequences) taken from the libraries and from the program itself. These live in the program's executable memory.

In practice we use sequences that end with a **ret** instruction.
This makes them useful to us, as we can chain these code chunks (which are usually called 'gadgets') to build the bigger piece of code we need.
After a gadget has been executed, the execution flow can be set up so that the next gadget is executed, and so on.
With some special gadgets we can control the stack and chain as many calls as we want.

An Intel-syntax example can be as simple as this:

```shell
pop eax ;ret
```

By giving enough reusable code, ROP is _Turing complete_ [^17].

But how do we find and execute these gadgets?

We could disassemble binaries by hand and look for them, but that takes a lot of effort.
Luckily, there are tools we can use.

As an example we use [radare2](https://github.com/radare/radare2), a multipurpose reverse-engineering tool. Dedicated gadget finders such as [ROPgadget](https://github.com/JonathanSalwan/ROPgadget) and [ropper](https://github.com/sashs/ropper) are also widely used.

Let's once again use the vulnerable program from Task 1 as our target.
The tutorial for ROP, with an example of using radare2 (and pwntools) with it, is [here](../readings/radare2-and-gadgets/).

A simple but practical demonstration of the ROP technique can be found [here](https://tc.gts3.org/cs6265/2016/l/lab07-rop/README-tut.txt).

Extra: The white paper that introduced ROP can be found here [^18].

> _**Try to get the previously mentioned example (`ROP_hello`) [here](/course-assets/software-hardware-security/week-03/src/ROP_hello.py) working by yourself. Next, make a simple example implementation of the ROP technique. This could be spawning a local shell, for example. To keep it different from the ret2libc method, print some text before spawning the shell and also print something after exiting the shell. That way you apply a ROP chain.**_

Tip: If you are a bit unlucky and face function addresses containing null bytes on a non-ASCII-Armored system, try alternative functions. For example, the `putchar` function has the `putchar_unlocked` alternative.

Extra: What if you use symbols with `pwntools` and load the `libc` binary with it as well? Then you can avoid hardcoded addresses altogether.

> [!NOTE]
> The external grading system grades this task automatically. It uses the container targets that [docker/README.md](../readings/remote-targets/) describes. You can build the same targets and test your exploit locally before you submit it. Each target is a network service, and it prints the flag when your exploit succeeds. You can prepare with those containers before the external system becomes public.
> In this case, the ROP demonstration must read root-owned flag by using the `setuid` process capabilities. Spawning a shell would drop your privileges, so you must make a proper chain to read and print the contents of the leaked flag address with your ROP chain.

[^16]: [NX bit](https://en.wikipedia.org/wiki/NX_bit)

[^17]: [Microgadgets: Size Does Matter In Turing-complete Return-oriented Programming](https://publications.sba-research.org/publications/woot12.pdf)

[^18]: [The Geometry of Innocent Flesh on the Bone: Return-into-libc without Function Calls (on the x86)](https://hovav.net/ucsd/dist/geometry.pdf)
