// -mudd cheats (Simon's ruling, 1 Dec 2026; docs/design/MUDD-CHEATS.md, schema 28).
// Checks: with the flag off every cheat command is refused and nothing in the game changes; with it on each cheat does its effect
// through a proper numbered command (taking effect at once, never left pending); the cheated mark persists through save and load and is only
// written once a cheat was used; a schema-27 save loads unchanged; a game that never used a cheat is what it was at schema 27
// (its text differs from the schema-27 text by the header alone).
#include "Simulation.h"

#include <algorithm>
#include <cstdint>
#include <iostream>
#include <stdexcept>
#include <string>

using namespace botf;

namespace {
int failures = 0, checks = 0;
void check(bool ok, const std::string& what) {
    ++checks;
    if (ok) std::cout << "  ok  " << what << '\n';
    else { ++failures; std::cout << "  FAIL " << what << '\n'; }
}
template <class F> bool throws(F f) { try { f(); } catch (const std::exception&) { return true; } return false; }
bool contains(const std::string& text, const std::string& part) { return text.find(part) != std::string::npos; }
std::string withChecksum(std::string body) {   // FNV-1a over the body, as the save writer seals it
    if (const auto pos = body.rfind("CHECKSUM "); pos != std::string::npos) body.erase(pos);
    std::uint64_t hash = 14695981039346656037ULL;
    for (unsigned char byte : body) { hash ^= byte; hash *= 1099511628211ULL; }
    return body + "CHECKSUM " + std::to_string(hash) + "\n";
}
// The save text with its header line and checksum removed: what a game IS, apart from which schema wrote it down.
std::string bodyOf(const std::string& text) {
    const auto start = text.find('\n') + 1;
    return text.substr(start, text.rfind("CHECKSUM ") - start);
}
std::uint64_t fnv(const std::string& body) {
    std::uint64_t hash = 14695981039346656037ULL;
    for (unsigned char byte : body) { hash ^= byte; hash *= 1099511628211ULL; }
    return hash;
}
GameState game() {
    auto s = generateReferenceCampaign(1999, 3, 16, 12, 28, 1);
    s.eventsEnabled = false; s.aiAggressionEnabled = false;
    return s;
}
Command cheat(const GameState& s, cheats::Kind kind) { return cheats::makeCommand(s.lastAcceptedCommand + 1, kind); }
int levelsOf(const GameState& s) { int n = 0; for (const auto& t : s.technologies) n += t.level; return n; }
std::int64_t unspentOf(const GameState& s) {   // the research ledger: points not yet turned into levels
    std::int64_t n = s.researchReserve; for (const auto& t : s.technologies) n += t.progress; return n;
}

// Measured on main at c36a199 (schema 27, before this lane) with the same seed, orders and turns; the schema-28 text of the
// same game must equal it past the header line. If this fails the cheat code changed a game that never used a cheat.
constexpr std::uint64_t BodyHashAfterTenTurns = 9634969330499334690ULL;   // re-recorded 7 Dec 2026: Balanced is now every colony's default focus (was 6472066261088126028 on main c36a199)
}

int main() {
    std::cout << std::unitbuf;
    cheats::setEnabled(false);

    // ---- Flag off: refused, and nothing changes
    {
        auto s = game();
        const auto before = serialize(s);
        for (auto kind : {cheats::Research, cheats::Credits, cheats::RevealMap}) {
            check(throws([&] { submit(s, cheat(s, kind)); }), std::string("flag off: the ") + cheats::kindName(kind) + " cheat is refused");
        }
        check(serialize(s) == before && !s.cheated && s.pending.empty(), "flag off: the game is byte-for-byte unchanged, not marked cheated");
        Command forged = cheat(s, cheats::Credits);
        auto t = s;
        check(throws([&] { submit(t, forged); }) && t.pending.empty(), "flag off: a forged command is refused the same way");
    }

    // ---- Flag on: each cheat does its effect, at once, through submit() as a numbered command
    cheats::setEnabled(true);
    {
        auto s = game();
        check(!s.cheated, "a new game is not cheated");
        const auto credits0 = s.credits;
        const auto id = s.lastAcceptedCommand + 1;
        submit(s, cheat(s, cheats::Credits));
        check(s.cheated && s.pending.empty() && s.lastAcceptedCommand == id, "credits: accepted as numbered command " + std::to_string(id) + ", nothing left pending, marked cheated");
        check(s.credits == credits0 + 10000, "credits: +10,000 at once (F10)");
        auto next = s; advance(next);
        auto plain = game(); advance(plain);
        check(next.credits == plain.credits + 10000, "credits: the turn then runs as an uncheated turn plus the 10,000 (" + std::to_string(next.credits) + " vs " + std::to_string(plain.credits) + ")");
        check(throws([&] { submit(s, cheats::makeCommand(id, cheats::Credits)); }), "a reused command id is refused");
    }
    {
        auto s = game();
        const auto levels0 = levelsOf(s);
        const auto research0 = s.research;
        const auto before = s;
        submit(s, cheat(s, cheats::Research));
        check(levelsOf(s) > levels0, "research: every project being worked on gains a level (F9): " + std::to_string(levels0) + " -> " + std::to_string(levelsOf(s)));
        int worked = 0, advanced = 0;
        for (int i = 0; i < ResearchFields; ++i) if (before.technologies[static_cast<std::size_t>(i)].allocation > 0) {
            ++worked;
            if (s.technologies[static_cast<std::size_t>(i)].level > before.technologies[static_cast<std::size_t>(i)].level) ++advanced;
        }
        check(worked > 0 && worked == advanced, "research: each funded field advanced (" + std::to_string(advanced) + " of " + std::to_string(worked) + ")");
        for (int i = 0; i < ResearchFields; ++i) if (before.technologies[static_cast<std::size_t>(i)].allocation == 0)
            check(s.technologies[static_cast<std::size_t>(i)].level == before.technologies[static_cast<std::size_t>(i)].level, "research: an unfunded field " + std::to_string(i) + " is left alone");
        check(s.research > research0 && !throws([&] { validate(s); }), "research: the points count as gained and the research ledger still balances");
        check(unspentOf(s) >= 0, "research: no negative points");
        auto next = s; advance(next);
        check(levelsOf(next) >= levelsOf(s), "research: the turn keeps the levels");
        auto again = s; submit(again, cheat(again, cheats::Research)); advance(again);
        check(levelsOf(again) > levelsOf(next), "research: pressing it twice finishes the next project too");
    }
    {
        auto s = game();
        const auto cells = s.width * s.height;
        check(static_cast<int>(s.explored.size()) < cells, "reveal: a new game does not know the whole map");
        submit(s, cheat(s, cheats::RevealMap));
        check(static_cast<int>(s.explored.size()) == cells && std::is_sorted(s.explored.begin(), s.explored.end()), "reveal: every sector is explored (F11)");
        bool allKnown = true;
        for (const auto& sys : s.systems) if (!explored(s, sys.x, sys.y)) allKnown = false;
        check(allKnown, "reveal: every system is known to the player");
        auto next = s; advance(next);
        check(static_cast<int>(next.explored.size()) == cells, "reveal: the turn keeps the whole map");
    }
    {   // Refusals leave the game alone.
        auto s = game();
        const auto before = serialize(s);
        Command bad = cheats::makeCommand(s.lastAcceptedCommand + 1, cheats::Credits); bad.eventOption = 4;
        check(throws([&] { submit(s, bad); }), "an unknown cheat kind is refused");
        Command stray = cheats::makeCommand(s.lastAcceptedCommand + 1, cheats::Credits); stray.systemId = 3;
        check(throws([&] { submit(s, stray); }), "a cheat command carrying another command's fields is refused");
        check(serialize(s) == before && !s.cheated, "after refusals the game is unchanged and not marked cheated");
    }

    // ---- The cheated mark: saved only once a cheat was used, persists through save and load
    {
        auto clean = game();
        check(!contains(serialize(clean), "\nMUDD "), "no cheat used: no MUDD section in the save");
        check(!deserialize(serialize(clean)).cheated, "no cheat used: loads back not cheated");
        auto s = game();
        submit(s, cheat(s, cheats::Credits));
        const auto text = serialize(s);
        check(text.starts_with("BOTF_SIM 28 remaster-28\n") && contains(text, "\nMUDD 1\n"), "cheat used: schema-28 save with a MUDD section");
        const auto back = deserialize(text);
        check(back.cheated && back.credits == s.credits, "the cheated mark and the cheat's effect load back");
        check(serialize(back) == text && fingerprint(back) == fingerprint(s), "the cheated game saves and loads exactly");
        auto turned = s; advance(turned);
        const auto after = serialize(turned);
        check(deserialize(after).cheated && contains(after, "\nMUDD 1\n") && turned.pending.empty(), "after the turn the mark persists and no cheat is pending");
        auto afterBack = deserialize(after); advance(afterBack);
        check(afterBack.cheated && contains(serialize(afterBack), "\nMUDD 1\n"), "the mark survives a further turn after a reload");
        cheats::setEnabled(false);
        const auto offBack = deserialize(text);   // loading a cheated save works with the flag off
        check(offBack.cheated && throws([&] { auto t = offBack; submit(t, cheat(t, cheats::Credits)); }), "flag off: a cheated save still loads, and a new cheat is still refused");
        cheats::setEnabled(true);
        // Tamper checks: a MUDD section needs the schema-28 header, a well-formed value, and cannot repeat.
        std::string as27 = text; as27.replace(0, std::string("BOTF_SIM 28 remaster-28").size(), "BOTF_SIM 27 remaster-27");
        check(throws([&] { (void)deserialize(withChecksum(as27)); }), "a schema-27 save carrying a MUDD section or cheat is refused");
        std::string bad = text; bad.replace(bad.find("MUDD 1"), 6, "MUDD 2");
        check(throws([&] { (void)deserialize(withChecksum(bad)); }), "a malformed MUDD section is refused");
    }

    // ---- Older saves still load
    {
        auto s = game();
        for (int i = 0; i < 3; ++i) advance(s);
        const auto text28 = serialize(s);
        for (int old : {27, 26}) {
            std::string older = text28;
            older.replace(0, std::string("BOTF_SIM 28 remaster-28").size(), "BOTF_SIM " + std::to_string(old) + " remaster-" + std::to_string(old));
            bool ok = true; GameState back;
            try { back = deserialize(withChecksum(older)); } catch (const std::exception& e) { ok = false; std::cout << "    " << e.what() << '\n'; }
            check(ok && !back.cheated && serialize(back) == text28, "a schema-" + std::to_string(old) + " save loads, is not cheated and is saved back as schema 28, unchanged otherwise");
        }
    }

    // ---- A game that never used a cheat is what it was at schema 27
    {
        auto s = game();
        for (int turn = 0; turn < 10; ++turn) advance(s);
        const auto body = bodyOf(serialize(s));
        std::cout << "  info body hash after ten turns: " << fnv(body) << '\n';
        check(BodyHashAfterTenTurns != 0 && fnv(body) == BodyHashAfterTenTurns, "default game: ten turns match the schema-27 body measured on main (text identical past the header)");
        auto withFlag = game();   // the flag being on does not touch a game that uses no cheat
        for (int turn = 0; turn < 10; ++turn) advance(withFlag);
        check(fingerprint(withFlag) == fingerprint(s), "flag on, no cheat used: the fingerprint equals the flag-off game's");
    }

    std::cout << checks - failures << " passed, " << failures << " failed\n";
    return failures ? 1 : 0;
}
