// Queue estimate scenarios (tester reports 29 Nov 2026): the estimate must follow the turn resolver.
//  (a) a blocked shipyard with positive industry is paused (no numeric ETA), with the reason;
//  (b) two small jobs finish on turns 1 and 2, not both on turn 1 (the resolver finishes one job per turn).
// Both are checked against the real resolver (advance) and through the web bridge JSON the browser UI reads.
#include "Simulation.h"

#include <cstdint>
#include <functional>
#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>

extern "C" const char* botf_call(const char* method, const char* args);

namespace {
using namespace botf;
void check(bool ok, const std::string& message) { if (!ok) throw std::runtime_error(message); }
std::string jsonEscape(const std::string& in) {
    std::string out;
    for (const unsigned char ch : in) {
        if (ch == '"' || ch == '\\') { out += '\\'; out += static_cast<char>(ch); }
        else if (ch == '\n') out += "\\n";
        else if (ch == '\r') out += "\\r";
        else if (ch == '\t') out += "\\t";
        else out += static_cast<char>(ch);
    }
    return out;
}
// Loads a state into the web bridge and returns the colony JSON the system screen reads.
std::string bridgeColonyJson(const GameState& s, int systemId) {
    const std::string load = "{\"data\":\"" + jsonEscape(serialize(s)) + "\"}";
    const std::string loaded = botf_call("load", load.c_str());
    check(loaded.find("\"ok\":true") != std::string::npos, "bridge load failed: " + loaded.substr(0, 200));
    const std::string args = "{\"systemId\":" + std::to_string(systemId) + "}";
    const std::string out = botf_call("colony", args.c_str());
    check(out.find("\"ok\":true") != std::string::npos, "bridge colony failed: " + out.substr(0, 200));
    return out;
}
// The "queue" array of the colony JSON, as the eta of each row (and paused reason).
struct Row { int eta = 0; std::string reason; };
std::vector<Row> queueRows(const std::string& json) {
    std::vector<Row> rows;
    const auto start = json.find("\"queue\":[");
    check(start != std::string::npos, "no queue array");
    const auto end = json.find("],\"queueBlocker\"", start);
    check(end != std::string::npos, "no queueBlocker after queue");
    std::size_t pos = start;
    while ((pos = json.find("\"eta\":", pos)) != std::string::npos && pos < end) {
        Row r; r.eta = std::stoi(json.substr(pos + 6));
        const auto pr = json.find("\"pausedReason\":\"", pos);
        const auto close = json.find('}', pos);
        if (pr != std::string::npos && pr < close) r.reason = json.substr(pr + 16, json.find('"', pr + 16) - (pr + 16));
        rows.push_back(r);
        pos += 6;
    }
    return rows;
}
Colony& playerColony(GameState& s) {
    for (auto& c : s.colonies) if (c.ownerId == s.playerEmpire) return c;
    throw std::runtime_error("no player colony");
}
int costOf(Building b) { return definition(b).industryCost; }
}

int main() {
    int passed = 0, failed = 0;
    const auto run = [&](const char* name, const std::function<void()>& fn) {
        try { fn(); ++passed; std::cout << "PASS " << name << std::endl; }
        catch (const std::exception& e) { ++failed; std::cout << "FAIL " << name << ": " << e.what() << std::endl; }
    };

    run("b: two small jobs finish on turns 1 and 2, in the estimate, the bridge JSON and the resolver", [] {
        CampaignSetup setup; setup.seed = 77; setup.empires = 5;
        auto s = newCampaign(setup);
        auto& c = playerColony(s);
        c.queue.clear(); c.overflow = 0;
        const int industry = economy(s, c).industry;
        check(industry >= 3, "test colony needs industry, has " + std::to_string(industry));
        const int remaining = industry * 4 / 10; // two jobs of "4 work" at 10 industry, scaled to this colony
        check(remaining >= 1 && remaining * 2 <= industry, "two jobs fit inside one turn of industry");
        for (const Building b : {Building::Farm, Building::Laboratory}) {
            Construction p(b);
            p.work = costOf(b) - remaining;
            c.queue.push_back(p);
        }
        check(constructionBlocker(s, c).empty(), "queue is not blocked: " + constructionBlocker(s, c));
        const auto rows = queueRows(bridgeColonyJson(s, c.systemId));
        check(rows.size() == 2, "two rows");
        check(rows[0].eta == 1 && rows[1].eta == 2, "bridge ETAs are 1 and 2, got " + std::to_string(rows[0].eta) + " and " + std::to_string(rows[1].eta));
        // The resolver is the ground truth.
        const int systemId = c.systemId;
        std::vector<int> done;
        for (int turn = 1; turn <= 3; ++turn) {
            const auto before = colonyAt(s, systemId)->queue.size();
            advance(s);
            const auto after = colonyAt(s, systemId)->queue.size();
            if (after < before) done.push_back(turn);
            check(before - after <= 1, "the resolver finishes at most one job a turn");
        }
        check(done.size() == 2 && done[0] == 1 && done[1] == 2, "resolver finished the jobs on turns 1 and 2");
    });

    run("a: a blocked shipyard with industry is paused with its reason, not given a number", [] {
        CampaignSetup setup; setup.seed = 77; setup.empires = 5;
        auto s = newCampaign(setup);
        auto& c = playerColony(s);
        c.queue.clear(); c.overflow = 0;
        c.shipyards = 1; c.shipyardEnabled = true; c.energy = c.factories * definition(Building::Factory).energyCost + c.laboratories * definition(Building::Laboratory).energyCost; // exactly the factories' power, none left for the yard: a yard with no power: constructionBlocker says "Shipyard is unpowered"
        c.queue.emplace_back(Building::ColonyShip);
        c.queue.emplace_back(Building::Scout);
        check(economy(s, c).industry > 0, "colony still has industry");
        const auto blocker = constructionBlocker(s, c);
        check(!blocker.empty(), "the shipyard blocks the job");
        const auto rows = queueRows(bridgeColonyJson(s, c.systemId));
        check(rows.size() == 2, "two rows");
        check(rows[0].eta < 0 && !rows[0].reason.empty(), "front row is paused with a reason (eta " + std::to_string(rows[0].eta) + ")");
        check(rows[1].eta < 0 && !rows[1].reason.empty(), "the row behind it is paused too (eta " + std::to_string(rows[1].eta) + ")");
        // The resolver confirms no work is done.
        const int systemId = c.systemId;
        advance(s);
        const auto* after = colonyAt(s, systemId);
        check(after->queue.size() == 2 && after->queue.front().work == 0, "the resolver advanced no work");
    });

    if (failed) { std::cout << "FAILED " << passed << " passed, " << failed << " failed" << std::endl; return 1; }
    std::cout << "ALL " << passed << " QUEUE ESTIMATE SCENARIOS PASSED" << std::endl;
    return 0;
}
