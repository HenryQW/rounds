import Foundation
import TestDefaults
import Testing

@Test func memoryDefaultsKeepTypesAndCopiesAndReadNoRealDomain() throws {
    let defaults = MemoryDefaults()
    #expect(UserDefaults.standard.object(forKey: "AppleLanguages") != nil)
    #expect(defaults.object(forKey: "AppleLanguages") == nil)

    defaults.set(true, forKey: "bool")
    defaults.set(1, forKey: "int")
    defaults.set(1.5, forKey: "double")
    defaults.set(Float(2.5), forKey: "float")
    defaults.set("text", forKey: "string")
    defaults.set(["a"], forKey: "array")
    defaults.set(["on": true, "count": 1], forKey: "dictionary")
    defaults.set(Data([7]), forKey: "data")
    defaults.set(Date(timeIntervalSince1970: 9), forKey: "date")
    #expect(defaults.bool(forKey: "bool") && defaults.integer(forKey: "int") == 1)
    #expect(defaults.double(forKey: "double") == 1.5 && defaults.float(forKey: "float") == 2.5)
    #expect(defaults.string(forKey: "string") == "text" && defaults.data(forKey: "data") == Data([7]))
    #expect(defaults.array(forKey: "array") as? [String] == ["a"] && defaults.stringArray(forKey: "array") == ["a"])
    #expect(defaults.object(forKey: "date") as? Date == Date(timeIntervalSince1970: 9))
    let dictionary = try #require(defaults.dictionary(forKey: "dictionary"))
    for (flag, number) in [(defaults.object(forKey: "bool"), defaults.object(forKey: "int")), (dictionary["on"], dictionary["count"])] {
        #expect(CFGetTypeID(flag as CFTypeRef) == CFBooleanGetTypeID())
        #expect(CFGetTypeID(number as CFTypeRef) == CFNumberGetTypeID())
    }

    let list = NSMutableArray(object: "a")
    defaults.set(list, forKey: "array")
    list.add("b")
    #expect(defaults.stringArray(forKey: "array") == ["a"])

    defaults.removeObject(forKey: "int")
    defaults.set(nil, forKey: "string")
    #expect(defaults.object(forKey: "int") == nil && defaults.string(forKey: "string") == nil)
    #expect(defaults.integer(forKey: "int") == 0)
}
