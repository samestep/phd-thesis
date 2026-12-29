#import "lib.typ": (
  bnf, choice, citet, diff, moss-footnote, opt, seq, snippet, style, title-page,
)

#show: style

#title-page(
  title: [Ambient Polymorphism],
  author: [Sam Estep],
  committee: (([Joshua Sunshine, Chair], [Carnegie Mellon University]),),
)

== Abstract

This proposal introduces a novel programming language mechanism for "ambient" polymorphism, which reduces the cost of genericity by making generic code look just like normal code, eschewing type-driven resolution of generic parameters. The approach can be thought of as a recasting of ML-style module systems from being "module-first" to being "symbol-first". Some powerful software performance engineering techniques are currently underused due to how unergonomic they are to use in most languages. Ambient polymorphism makes those techniques significantly more ergonomic, enabling their much broader use.

#set heading(numbering: "1.")

= Introduction

The following SQL query @numacc4 asks for the standard deviation of a list that contains the number 10000000.2 followed by many repetitions of the two numbers exactly $frac(1, 10, style: "skewed")$ away from it:

#snippet("postgres/NumAcc4.sql")

The standard deviation of this list is $frac(1, 10, style: "skewed")$. However, PostgreSQL 11.22 (#cite(<postgresql2023>, form: "year")) returns zero.

Why?

Up until version 12, Postgres computed `stddev` by first computing $a = sum x$ and $b = sum x^2$ ...

#snippet("vendor/postgres/src/backend/utils/adt/float.c", from: 2727, to: 2731)

... and then computing $N b - a^2$:

#snippet("vendor/postgres/src/backend/utils/adt/float.c", from: 2942, to: 2947)

The issue is that these two numbers are really big, and the difference between them is really small. So when you subtract them, you get _catastrophic cancellation_: little rounding errors in $N b$ and $a^2$ drown out the actual difference we're trying to compute.

This bug was eventually discovered by a third-party domain expert @schubert2018bug who was searching for instances of this exact formula. This dependence on deep expertise is unfortunate, because in theory it's very simple to find these sorts of bugs; simply observe what happens when the program is run with higher precision:

#quote(block: true, attribution: <kahan2006>)[
  Higher precision will very often estimate a "correct" path well enough. To this end, imagine a debugger that can transform a given subprogram p, whose literal constants and variables x, y, z,~... have been declared by the programmer to have precisions thought adequate at the time, into an analogous subprogram P whose corresponding literal constants and variables X, Y, Z,~... are declared by the debugger to have greater precisions, preferably about twice as great. Then the debugger can execute both programs p and P simultaneously (actually interleaved) with the same input (or copies of it if the subprogram will change it) and compare their progress to see where one of the variables x, y, z,~... first departs excessively from its analog X, Y, Z,~...~.
]

But the reason we have to _imagine_ such a tool is because we would have to go out of our way to create it. The programming languages we use do not make it easy to perform such transformations unless one plan ahead and writes less straightforward code in the hope that it will pay off later. Of course, often it doesn't pay off. So often the smart thing to do is to avoid paying the cost of extra complexity by just writing the straightforward code in the first place.

This document proposes a novel programming language design which we call _ambient polymorphism_, with the following thesis:

#quote(block: true)[
  *The cost of writing programs that are flexible by default can be greatly reduced by decoupling polymorphism from dataflow.*
]

#figure(
  placement: top,
  snippet("examples/moss/NumAcc4.moss"),
  caption: [The NumAcc4 failure example in Moss.],
) <stddev-moss>

@stddev-moss shows the numerically unstable standard deviation algorithm translated into _Moss_, an experimental programming language that reifies ambient polymorphism.

#figure(
  placement: top,
  kind: raw,
  diff(
    (path: "examples/moss/NumAcc4.moss"),
    (path: "examples/moss/NumAcc4Precise.moss"),
    context-lines: 2,
  ),
  caption: [Switching from double precision to double-double precision.],
) <stddev-precise>

Even though this program is statically typed and does not explicitly define a generic type parameter for floating-point precision, it nonetheless benefits from Moss's ambient polymorphism. @stddev-precise shows how only a couple lines of code are required to switch from double precision to double-double precision. This modified program prints `0.1`.

@completed describes the theory, language design and current implementation. @proposed sketches out a plan for evaluation. @related situates this work within the body of relevant research literature.

= Completed work <completed>

Here's the high-level overview:

- The concept of ambient polymorphism is reified in a full programming language called Moss.
- The semantics of Moss, including proofs of soundness and safety theorems, are implemented in Rocq. This document presents a simplified version of the same semantics.
- In @static we define static semantics for Moss, with the outermost judgment $tack.r S : W$ meaning the source program $S$ is well-formed and gives rise to a semantic "world" $W$.
- If a Moss program is well-formed then it must successfully elaborate into the lower-level representation we define in @elaboration.
- In @dynamic we define dynamic semantics for the elaborated representation. If a Moss program is well-formed then its elaboration never goes wrong when executed.
- Moss's verified Rocq reference implementation is too slow to be practical for nontrivial programs; @implementation describes Moss's self-hosting compiler which provides more reasonable performance and is differentially tested against the reference implementation.

== Static semantics <static>

#figure(
  placement: top,
  kind: image,
  text(10pt, bnf(
    (
      [Source tree],
      $cal(S)$,
      ([$(omega_0, omega_sans("pre"), #seq[$omega ↦ F$])$],),
    ),
    ([File], $F$, ([#seq[$m$] #seq[$d$]],)),
    (
      [Import],
      $m$,
      ([`import` $q_0$ `as` $x$],),
    ),
    (
      [Selection],
      $kappa$,
      (
        [$p$`::`$x$ #opt(grouped: true)[`as` $x$]],
        [`.`$p$`::`$x$ #opt(grouped: true)[`as .`$x$]],
        [$p$`::*`],
      ),
    ),
    ([Path], $p$, ($x$, [$p$`::`$x$])),
    ([Head], $h$, ($p$, [$p$`.`$x$])),
    (
      [Specification],
      $s$,
      ([$p$#opt[`[`#seq[$p$` = `$r$]`]`]], $q$),
    ),
    (
      [Method specification],
      $q$,
      ([$p$`.`$x$#opt[`[`#seq[$p$` = `$r$]`]`]],),
    ),
    ([Type reference], $r$, ([$p$#opt[`[`#seq[$p$` = `$r$]`]`]],)),
    ([Assume item], $a$, ($h$, [$r$` = `$r$])),
    ([Context item], $c$, ($s$, [$r$` = `$r$])),
    (
      [Type],
      $tau$,
      (
        $r$,
        `This`,
        `()`,
        `|`,
        [`{`#seq[$x$`: `$tau$]`}`],
        [$tau_1$ `|` $dots$ `|` $tau_n$ $(n >= 2)$],
      ),
    ),
    (
      [Declaration],
      $d$,
      (
        [`use` $kappa$],
        [`assume` #seq[$a$]` {`#seq[$d$]`}`],
        [`context` $x$` = `#seq[$c$]],
      ),
      (
        [`type` $x$],
        [`type` $x$` = `$tau$],
        [`val` $x$`: `$tau$ #opt(grouped: true)[`= `$e$]],
      ),
      ([`tag` $x$], [`tag` $x$#opt[`[`#seq[$x$]`]`]`(`$tau$`)`]),
      ([`fn` $f$`(`#seq[$x$`: `$tau$]`): `$tau$ #opt[$b$]],),
      ([`functor` $x$#opt[`[`#seq[$x$]`]`]`: `#seq[$s$]` -> `#seq[$s$]],),
      ([`functor` $x$`: `#seq[$s$]` -> `#seq[$s$]` {`#seq[$w$]`}`],),
    ),
    ([Function name], $f$, ($x$, [$x$`.`$x$], [`.`$x$])),
    ([Binding form], $j$, ([$x$#opt(grouped: true)[`: `$tau$]],)),
    ([Block], $b$, ([`{`#seq[$i$] #opt[$e$]`}`],)),
    (
      [Statement],
      $i$,
      ([`let` $j$` = `$e$], [`var` $j$` = `$e$], [$x$` = `$e$], $w$),
      ([`loop` $b$], $e$),
    ),
    ([Use or bind], $w$, ([`use` $kappa$], [`bind` $beta$])),
    (
      [Bind item],
      $beta$,
      ($p$, [$p$` = `$r$], [$p$` = `$e$], [$p$` = `$p'$], [$q$` = `$h$]),
    ),
    (
      [Expression],
      $e$,
      ($p$, `()`, `this`, $b$, [`{`#seq[$x$` = `$e$]`}`]),
      ([$p$`(`#seq[$e$]`)`], $r ⟨e⟩$, [$e$`.`$x$], [$e$`.`$p$`(`#seq[$e$]`)`]),
      ([`match` $e$` {`#seq[$pi$` => `$e$]`}`], [`return` $e$], `break`),
    ),
    (
      [Pattern],
      $pi$,
      (`_`, $p$, [$p$`(`$x$`)`], [$p$`{`#seq[$x$` = `#choice($x$, `_`)]`}`]),
    ),
  )),
  caption: [The abstract syntax of Moss. $x$ ranges over names, including the fresh names introduced by desugaring, and $q_0$ is a quoted path starting with `./` or `../`. $X^?$ marks an optional part, and $overline(X)$ is a possibly empty sequence. $r ⟨e⟩$ constructs a tag with payload $e$.],
) <syntax>

@syntax gives the abstract syntax for Moss. The top-level node is a _source tree_ $S$ which maps file paths $omega$ to source files $F$. We distinguish two special file paths: $omega_"pre"$ is the _prelude_, which exports all the symbols available by default to every file outside of the standard library; and $omega_0$ is the _entry point_, which contains the `main` function.

== Elaboration <elaboration>

== Dynamic semantics <dynamic>

== Implementation <implementation>

The full syntax and static and dynamic semantics are formalized in Rocq, with a type safety theorem connecting the two, a reference implementation verified sound against those semantics, and a self-hosting compiler that is tested to agree with the reference implementation.#moss-footnote()

= Proposed work <proposed>

= Related work <related>

#bibliography("refs.yml", style: "chicago-author-date")
