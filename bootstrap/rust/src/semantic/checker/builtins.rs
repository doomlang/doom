use super::*;

impl Checker<'_, '_> {
    pub(super) fn builtin_call(
        &mut self,
        id: NodeId,
        builtin: Builtin,
        args: &[NodeId],
    ) -> Result<(Type, Resolution), Diagnostic> {
        match (builtin, args) {
            (Builtin::SimdMake, [_, _, _, _]) => {
                for &lane in args {
                    self.expression(lane, Some(Type::I32))?;
                }
                Ok((Type::I32x4, Resolution::SimdMake))
            }
            (Builtin::SimdLane, [vector, index]) => {
                self.expression(*vector, Some(Type::I32x4))?;
                self.expression(*index, Some(Type::I32))?;
                Ok((Type::I32, Resolution::SimdLane))
            }
            (Builtin::SimdBinary(op), [lhs, rhs]) => {
                self.expression(*lhs, Some(Type::I32x4))?;
                self.expression(*rhs, Some(Type::I32x4))?;
                Ok((Type::I32x4, Resolution::SimdBinary(op)))
            }
            (Builtin::OpenRead | Builtin::OpenWrite, [path]) => {
                let node = self.tree.node(*path);
                if !matches!(node.kind, NodeKind::StringLiteral) {
                    return Ok((
                        Type::File,
                        Resolution::RuntimePath {
                            buffer: self.buffer(*path)?,
                            write: matches!(builtin, Builtin::OpenWrite),
                        },
                    ));
                }
                let quoted = self.source.slice(node.span).unwrap();
                let path = &quoted[1..quoted.len() - 1];
                if path.is_empty() || path.len() > 4096 {
                    return Err(Diagnostic::new(
                        node.span,
                        "file path must contain 1 to 4096 bytes",
                    ));
                }
                let index = self.literals.len() as u32;
                self.literals.push(path.into());
                Ok((
                    Type::File,
                    Resolution::OpenFile {
                        path: index,
                        write: matches!(builtin, Builtin::OpenWrite),
                    },
                ))
            }
            (Builtin::OpenStream(write), [path]) => Ok((
                Type::FileStream,
                Resolution::OpenStream {
                    path: self.buffer(*path)?,
                    write,
                },
            )),
            (Builtin::StreamStatus, [owner]) => {
                Ok((Type::I32, Resolution::StreamStatus(self.stream(*owner)?)))
            }
            (Builtin::ReadChunk, [owner, limit, output]) => {
                let stream = self.stream(*owner)?;
                self.expression(*limit, Some(Type::I32))?;
                let output = self.writable_buffer(*output)?;
                Ok((Type::I32, Resolution::ReadChunk { stream, output }))
            }
            (Builtin::WriteChunk, [owner, input, start, end]) => {
                let stream = self.stream(*owner)?;
                let input = self.buffer(*input)?;
                self.expression(*start, Some(Type::I32))?;
                self.expression(*end, Some(Type::I32))?;
                Ok((Type::I32, Resolution::WriteChunk { stream, input }))
            }
            (Builtin::ReadByte, [owner]) => {
                Ok((Type::I32, Resolution::ReadFile(self.file(*owner)?)))
            }
            (Builtin::WriteByte, [owner, value]) => {
                let slot = self.file(*owner)?;
                self.expression(*value, Some(Type::I32))?;
                Ok((Type::Void, Resolution::WriteFile(slot)))
            }
            (Builtin::Sha256Parts, [input, output]) => {
                let input_slot = self.buffer(*input)?;
                let output_slot = self.writable_buffer(*output)?;
                if input_slot == output_slot {
                    return Err(self.error(*output, "checksum input and output must be distinct"));
                }
                Ok((
                    Type::I32,
                    Resolution::Sha256Parts {
                        input: input_slot,
                        output: output_slot,
                    },
                ))
            }
            (Builtin::Sha256Bytes, [input, output]) => {
                let input_slot = self.buffer(*input)?;
                let output_slot = self.writable_buffer(*output)?;
                if input_slot == output_slot {
                    return Err(self.error(*output, "checksum input and output must be distinct"));
                }
                Ok((
                    Type::I32,
                    Resolution::Sha256Bytes {
                        input: input_slot,
                        output: output_slot,
                    },
                ))
            }
            (Builtin::TryCreateDirectory, [path]) => Ok((
                Type::I32,
                Resolution::TryCreateDirectory(self.buffer(*path)?),
            )),
            (Builtin::TryListDir, [path, output]) => {
                let path_slot = self.buffer(*path)?;
                let output_slot = self.writable_buffer(*output)?;
                if path_slot == output_slot {
                    return Err(
                        self.error(*output, "file path and directory output must be distinct")
                    );
                }
                Ok((
                    Type::I32,
                    Resolution::TryListDir {
                        path: path_slot,
                        output: output_slot,
                    },
                ))
            }
            (Builtin::TryCanonicalPath, [path, output]) => {
                let path_slot = self.buffer(*path)?;
                let output_slot = self.writable_buffer(*output)?;
                if path_slot == output_slot {
                    return Err(
                        self.error(*output, "file path and canonical output must be distinct")
                    );
                }
                Ok((
                    Type::I32,
                    Resolution::TryCanonicalPath {
                        path: path_slot,
                        output: output_slot,
                    },
                ))
            }
            (Builtin::TryReadFile, [path, limit, output]) => {
                let path_slot = self.buffer(*path)?;
                let output_slot = self.writable_buffer(*output)?;
                if path_slot == output_slot {
                    return Err(self.error(*output, "file path and read buffer must be distinct"));
                }
                self.expression(*limit, Some(Type::I32))?;
                Ok((
                    Type::I32,
                    Resolution::TryReadFile {
                        path: path_slot,
                        output: output_slot,
                    },
                ))
            }
            (Builtin::TryWriteFile, [path, input]) => {
                let path = self.buffer(*path)?;
                let input = self.buffer(*input)?;
                Ok((Type::I32, Resolution::TryWriteFile { path, input }))
            }
            (Builtin::TryReplaceFile, [path, input]) => {
                let path = self.buffer(*path)?;
                let input = self.buffer(*input)?;
                Ok((Type::I32, Resolution::TryReplaceFile { path, input }))
            }
            (Builtin::CanonicalPath, [path]) => {
                Ok((Type::Buffer, Resolution::CanonicalPath(self.buffer(*path)?)))
            }
            (Builtin::ArgumentCount, []) => Ok((Type::I32, Resolution::ArgumentCount)),
            (Builtin::PrintBytes, [buffer]) => {
                Ok((Type::Void, Resolution::PrintBytes(self.buffer(*buffer)?)))
            }
            (Builtin::AppendLiteral, [output, literal]) => {
                let output = self.writable_buffer(*output)?;
                let node = self.tree.node(*literal);
                if !matches!(node.kind, NodeKind::StringLiteral) {
                    return Err(self.error(*literal, "expected a string literal"));
                }
                let quoted = self.source.slice(node.span).unwrap();
                let text = &quoted[1..quoted.len() - 1];
                if text.len() > 4096 {
                    return Err(self.error(*literal, "string literal exceeds 4096 bytes"));
                }
                let literal = self.literals.len() as u32;
                self.literals.push(text.into());
                Ok((Type::Bool, Resolution::AppendLiteral { output, literal }))
            }
            (Builtin::PrintLine, [literal]) => {
                let node = self.tree.node(*literal);
                if !matches!(node.kind, NodeKind::StringLiteral) {
                    return Err(self.error(*literal, "println expects a string literal"));
                }
                let quoted = self.source.slice(node.span).unwrap();
                let text = &quoted[1..quoted.len() - 1];
                if text.len() > 4096 {
                    return Err(self.error(*literal, "println literal exceeds 4096 bytes"));
                }
                let index = self.literals.len() as u32;
                self.literals.push(text.into());
                Ok((Type::Void, Resolution::PrintLine(index)))
            }
            (Builtin::Argument, [index]) => {
                self.expression(*index, Some(Type::I32))?;
                Ok((Type::Buffer, Resolution::Argument))
            }
            (Builtin::NewBuffer, []) => Ok((Type::Buffer, Resolution::NewBuffer)),
            (
                Builtin::PushByte | Builtin::PushWord | Builtin::BufferByte | Builtin::ByteOrEof,
                [owner, operand],
            ) => {
                let slot = self.buffer(*owner)?;
                self.expression(*operand, Some(Type::I32))?;
                if matches!(builtin, Builtin::PushByte | Builtin::PushWord) {
                    if !self.local(*owner)?.ty.writable_buffer() {
                        return Err(self.error(*owner, "cannot mutate a read-only buffer borrow"));
                    }
                    Ok((
                        Type::Void,
                        if matches!(builtin, Builtin::PushWord) {
                            Resolution::PushWord(slot)
                        } else {
                            Resolution::PushByte(slot)
                        },
                    ))
                } else {
                    Ok((
                        Type::I32,
                        if matches!(builtin, Builtin::ByteOrEof) {
                            Resolution::ByteOrEof(slot)
                        } else {
                            Resolution::BufferByte(slot)
                        },
                    ))
                }
            }
            (Builtin::SetWord, [owner, offset, value]) => {
                let slot = self.writable_buffer(*owner)?;
                self.expression(*offset, Some(Type::I32))?;
                self.expression(*value, Some(Type::I32))?;
                Ok((Type::Void, Resolution::SetWord(slot)))
            }
            (Builtin::Truncate, [owner, length]) => {
                let slot = self.writable_buffer(*owner)?;
                self.expression(*length, Some(Type::I32))?;
                Ok((Type::Void, Resolution::Truncate(slot)))
            }
            (Builtin::BufferLen, [owner]) => {
                Ok((Type::I32, Resolution::BufferLen(self.buffer(*owner)?)))
            }
            _ => Err(self.error(id, "wrong argument count for standard library function")),
        }
    }
}
