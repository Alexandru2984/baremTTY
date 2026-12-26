<*
 Generates C3 client bindings from a Wayland protocol XML file.

 usage: wayland_bindings <protocol.xml> <output.c3>

 The output mirrors what `wayland-scanner client-header` emits as static inline C, which
 cannot be linked from C3: opaque proxy types, enum values, listener structs in event order
 and request wrappers using the opcode order of the XML. The `wl_interface` tables are not
 generated here; they come from libwayland-client or `wayland-scanner private-code`.
*>
module wayland_bindings;
import std::io, std::encoding::xml, std::collections;

excuse UNSUPPORTED_ARGUMENT;

fn int main(String[] args)
{
	if (args.len != 3)
	{
		io::eprintn("usage: wayland_bindings <protocol.xml> <output.c3>");
		return 2;
	}
	@pool()
	{
		if (catch err = generate(args[1], args[2]))
		{
			io::eprintfn("wayland_bindings: %s: %s", args[1], err);
			return 1;
		}
	};
	return 0;
}

fn void? generate(String input, String output)
{
	XmlDocument* doc = xml::tparse((String)file::load_temp(input)!)!;
	DString out;
	out.appendf("// Generated from the `%s` protocol by tools/wayland_bindings.c3. Do not edit.\n", doc.root.attr("name")!);
	out.append("module bt::wl;\n");
	foreach (node : doc.root.children)
	{
		if (node.name == "interface") emit_interface(&out, node)!;
	}
	file::save(output, out.str_view())!;
}

fn void? emit_interface(DString* out, XmlNode* iface)
{
	String name = iface.attr("name")!;
	String type = name.snake_to_pascal_copy(tmem);
	String upper = name.to_upper_tcopy();

	out.appendf("\n// %s\n\n", name);
	out.appendf("typedef %s = void;\n", type);
	out.appendf("extern WlInterface %s_interface @cname(\"%s_interface\");\n", name, name);
	out.appendf("const uint %s_VERSION = %s;\n", upper, iface.attr("version")!);

	foreach (node : iface.children)
	{
		if (node.name == "enum") emit_enum(out, node, upper)!;
	}
	emit_listener(out, iface, name, type)!;

	int opcode;
	bool has_destroy;
	foreach (node : iface.children)
	{
		if (node.name != "request") continue;
		if (node.attr("name")! == "destroy") has_destroy = true;
		emit_request(out, node, name, type, opcode++)!;
	}
	// Interfaces without a destroy request still need a way to release the client-side proxy.
	if (!has_destroy && name != "wl_display")
	{
		out.appendf("fn void %s.destroy(&self) => wl_proxy_destroy(self);\n", type);
	}
}

fn void? emit_enum(DString* out, XmlNode* node, String upper)
{
	String enum_name = node.attr("name")!.to_upper_tcopy();
	foreach (entry : node.children)
	{
		if (entry.name != "entry") continue;
		out.appendf("const uint %s_%s_%s = %s;\n", upper, enum_name, entry.attr("name")!.to_upper_tcopy(), entry.attr("value")!);
	}
}

fn void? emit_listener(DString* out, XmlNode* iface, String name, String type)
{
	DString fields;
	foreach (event : iface.children)
	{
		if (event.name != "event") continue;
		String event_name = event.attr("name")!;
		String fn_type = string::tformat("%s%sFn", type, event_name.snake_to_pascal_copy(tmem));
		out.appendf("alias %s = fn void(void* data, %s* self", fn_type, type);
		foreach (arg : event.children)
		{
			if (arg.name != "arg") continue;
			out.appendf(", %s %s", c3_type(arg)!, arg_name(arg)!);
		}
		out.append(");\n");
		fields.appendf("\t%s %s;\n", fn_type, safe_name(event_name));
	}
	if (!fields.len()) return;
	out.appendf("struct %sListener\n{\n%s}\n", type, fields.str_view());
	out.appendf("fn int %s.add_listener(&self, %sListener* listener, void* data) => wl_proxy_add_listener(self, listener, data);\n", type, type);
}

fn void? emit_request(DString* out, XmlNode* request, String iface_name, String type, int opcode)
{
	String name = request.attr("name")!;
	bool destructor = (request.attr("type") ?? "") == "destructor";

	DString params;
	DString values;
	String returns = "void";
	String new_interface = "null";
	String version = "wl_proxy_get_version(self)";
	String cast = "";

	foreach (arg : request.children)
	{
		if (arg.name != "arg") continue;
		String arg_ident = arg_name(arg)!;
		if (arg.attr("type")! == "new_id")
		{
			if (try target = arg.attr("interface"))
			{
				returns = string::tformat("%s*", target.snake_to_pascal_copy(tmem));
				new_interface = string::tformat("&%s_interface", target);
				values.append(", null");
			}
			else
			{
				// wl_registry.bind: the interface is chosen by the caller and sent on the wire.
				returns = "void*";
				new_interface = "target";
				version = "bind_version";
				params.append(", WlInterface* target, uint bind_version");
				values.append(", target.name, bind_version, null");
			}
			continue;
		}
		params.appendf(", %s %s", c3_type(arg)!, arg_ident);
		values.appendf(", %s", arg_ident);
	}
	if (returns != "void") cast = string::tformat("(%s)", returns);

	out.appendf("const uint %s_%s = %d;\n", iface_name.to_upper_tcopy(), name.to_upper_tcopy(), opcode);
	out.appendf("fn %s %s.%s(&self%s)\n{\n\t", returns, type, safe_name(name), params.str_view());
	if (returns != "void") out.append("return ");
	out.appendf("%swl_proxy_marshal_flags(self, %s_%s, %s, %s, %s%s);\n}\n",
		cast, iface_name.to_upper_tcopy(), name.to_upper_tcopy(), new_interface, version,
		destructor ? "WL_MARSHAL_FLAG_DESTROY" : "0", values.str_view());
}

fn String? c3_type(XmlNode* arg)
{
	switch (arg.attr("type")!)
	{
		case "int":    return "int";
		case "uint":   return "uint";
		case "fixed":  return "WlFixed";
		case "string": return "ZString";
		case "fd":     return "CInt";
		case "array":  return "WlArray*";
		case "object":
		case "new_id":
			if (try target = arg.attr("interface")) return string::tformat("%s*", target.snake_to_pascal_copy(tmem));
			return "void*";
		default:
			return UNSUPPORTED_ARGUMENT~;
	}
}

fn String? arg_name(XmlNode* arg) => string::tformat("%s_", arg.attr("name")!);

<* Methods and struct members share a namespace with C3 keywords and struct properties. *>
fn String safe_name(String name)
{
	switch (name)
	{
		case "error":
		case "enum":
		case "module":
		case "import":
		case "default": return string::tformat("%s_", name);
		default:        return name;
	}
}
